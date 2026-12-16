import hashlib, http.client, json, os, subprocess, sys, tempfile, textwrap, threading, time, unittest, urllib.error, urllib.request
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
import server

STUB_OK = textwrap.dedent("""
    import sys, time
    from pathlib import Path
    zp, work = sys.argv[1], Path(sys.argv[2])
    print("[00:00:00] $ colmap mapper --database_path x", flush=True)
    work.mkdir(parents=True, exist_ok=True)
    (work / "mvs").mkdir()
    import os
    (work / "inputs.txt").write_text(",".join(sorted(os.listdir(zp))) + ("+session" if (Path(zp).parent / "session.json").exists() else ""))
    (work / "model.glb").write_bytes(b"glTF-stub")
    (work / "preview.png").write_bytes(b"png")
    if "check" not in sys.argv:
        (work / "model_small.glb").write_bytes(b"glTF-small")
        (work / "model_obj.zip").write_bytes(b"PK-obj")
        (work / "report.json").write_text('{"photos": 10, "used": 8}')
    if "check" in sys.argv:
        (work / "coverage.json").write_text('{"good_pct": 80.0, "weak_pct": 12.0, "gap_pct": 8.0}')
    print("DONE", flush=True)
""")
STUB_FAIL = "import sys\nprint('\\nFAILED: ReconstructMesh exited with code 1.')\nsys.exit(1)\n"


def sha(b):
    return hashlib.sha256(b).hexdigest()


def make_files(n=1, tag=0):
    """A tiny scan: session.json plus n photos (different bytes each)."""
    files = {"session.json": b"{}"}
    for i in range(n):
        files[f"images/IMG_{i + 1:04d}.jpg"] = b"\xff\xd8\xff" + bytes([i, tag]) * 40
    return files


def manifest(files):
    return json.dumps({"files": [{"name": n, "size": len(b), "sha256": sha(b)} for n, b in sorted(files.items())]}).encode()


def seed_files(store, jid, files):
    """Put a complete scan on disk the way a finished sync leaves it."""
    store.set_manifest(jid, {n: {"size": len(b), "sha256": sha(b)} for n, b in files.items()})
    done = {}
    for n, b in files.items():
        p = store.scan_dir(jid) / n
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_bytes(b)
        done[n] = {"size": len(b), "sha256": sha(b)}
    store._save_json(jid, "done.json", done)


class Base(unittest.TestCase):
    stub = STUB_OK
    token = None

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        t = Path(self.tmp.name)
        (t / "p.py").write_text(self.stub)
        self.srv = server.make_server("127.0.0.1", 0, t / "data", t / "p.py", self.token, max_upload=10_000)
        self.url = f"http://127.0.0.1:{self.srv.server_address[1]}"
        threading.Thread(target=self.srv.serve_forever, daemon=True).start()

    def tearDown(self):
        self.srv.shutdown()
        self.tmp.cleanup()

    def req(self, path, method="GET", body=None, headers=None):
        r = urllib.request.Request(self.url + path, data=body, method=method, headers=headers or {})
        try:
            with urllib.request.urlopen(r) as resp:
                return resp.status, resp.read()
        except urllib.error.HTTPError as e:
            return e.code, e.read()

    def wait(self, jid, want, headers=None):
        for _ in range(100):
            _, b = self.req(f"/jobs/{jid}", headers=headers)
            j = json.loads(b)
            if j["status"] in want:
                return j
            time.sleep(0.1)
        self.fail(f"job stuck: {j}")

    # ---- sync helpers
    def create(self, files, quality="low", headers=None, body=None):
        code, b = self.req(f"/scans?quality={quality}", "POST", body if body is not None else manifest(files), headers)
        return code, json.loads(b)

    def put_file(self, jid, name, data, offset=0, n=None, headers=None):
        chunk = data[offset:] if n is None else data[offset:offset + n]
        h = {"Upload-Offset": str(offset), **(headers or {})}
        code, b = self.req(f"/scans/{jid}/files?name={name}", "PUT", chunk, h)
        return code, json.loads(b)

    def upload_missing(self, jid, files, missing, headers=None):
        for n in missing:
            code, r = self.put_file(jid, n, files[n], headers=headers)
            self.assertEqual((code, r["complete"]), (200, True), r)

    def sync(self, files, quality="low", headers=None):
        """Create the job, send every file, build; returns the job id."""
        code, r = self.create(files, quality, headers)
        self.assertEqual(code, 201, r)
        self.upload_missing(r["id"], files, r["missing"], headers)
        code, b = self.req(f"/scans/{r['id']}/build", "POST", None, headers)
        self.assertEqual(code, 202, b)
        return r["id"]

    def scan_path(self, jid, name=""):
        return Path(self.tmp.name) / "data" / jid / "scan" / name


class Flow(Base):
    def test_sync_to_model(self):
        jid = self.sync(make_files(2))
        j = self.wait(jid, {"done", "failed"})
        self.assertEqual(j["status"], "done", j)
        self.assertEqual(self.req(f"/jobs/{jid}/model.glb")[1], b"glTF-stub")
        self.assertEqual(self.req(f"/jobs/{jid}/preview.png")[0], 200)
        self.assertFalse((Path(self.tmp.name) / "data" / jid / "work" / "mvs").exists())
        self.assertEqual(len(json.loads(self.req("/jobs")[1])), 1)
        # the pipeline got the photos folder, with session.json next to it
        inputs = (Path(self.tmp.name) / "data" / jid / "work" / "inputs.txt").read_text()
        self.assertEqual(inputs, "IMG_0001.jpg,IMG_0002.jpg+session")

    def test_small_model_and_report(self):
        jid = self.sync(make_files())
        j = self.wait(jid, {"done"})
        self.assertEqual(j["small_size"], len(b"glTF-small"))
        self.assertEqual(j["report"]["used"], 8)
        self.assertEqual(self.req(f"/jobs/{jid}/model_small.glb")[1], b"glTF-small")
        self.assertEqual(j["obj_size"], 6)
        self.assertEqual(self.req(f"/jobs/{jid}/model_obj.zip")[1], b"PK-obj")
        jid = self.sync(make_files(), "check")
        self.assertIsNone(self.wait(jid, {"done"}).get("small_size"))
        self.assertEqual(self.req(f"/jobs/{jid}/model_small.glb")[0], 404)
        self.assertEqual(self.req(f"/jobs/{jid}/model_obj.zip")[0], 404)

    def test_check_quality_reports_coverage(self):
        j = self.wait(self.sync(make_files(), "check"), {"done", "failed"})
        self.assertEqual(j["status"], "done", j)
        self.assertEqual(j["coverage"]["gap_pct"], 8.0)
        self.assertIsNone(self.wait(self.sync(make_files(), "low"), {"done"}).get("coverage"))

    def test_model_before_done(self):
        jid = self.srv.RequestHandlerClass.store.new_job("low")
        self.assertEqual(self.req(f"/jobs/{jid}/model.glb")[0], 409)

    def test_the_zip_upload_is_gone(self):
        self.assertEqual(self.req("/jobs?quality=low", "POST", b"PK\x03\x04")[0], 404)
        self.assertEqual(self.req("/uploads?quality=low&size=10", "POST")[0], 404)
        self.assertEqual(self.req("/uploads/0123456789abcdef")[0], 404)


class Manifest(Base):
    def rejected(self, body, code, quality="low"):
        c, r = self.create(None, quality, body=body)
        self.assertEqual(c, code, r)
        self.assertEqual(self.req("/jobs")[1], b"[]")  # a rejected manifest leaves nothing behind

    def one(self, **kw):
        e = {"name": "images/IMG_0001.jpg", "size": 10, "sha256": "a" * 64, **kw}
        return json.dumps({"files": [e]}).encode()

    def test_invalid_manifests(self):
        self.rejected(b"not json", 400)
        self.rejected(b"{}", 400)
        self.rejected(b'{"files": "x"}', 400)
        self.rejected(b'{"files": [5]}', 400)
        self.rejected(b'{"files": []}', 400)  # no photos
        self.rejected(manifest({"session.json": b"{}"}), 400)  # no photos
        self.rejected(manifest(make_files()), 400, quality="ultra")
        self.rejected(self.one(size=0), 400)
        self.rejected(self.one(size=-1), 400)
        self.rejected(self.one(size="10"), 400)
        self.rejected(self.one(size=True), 400)
        self.rejected(self.one(sha256="XYZ"), 400)
        self.rejected(self.one(sha256="A" * 64), 400)  # lowercase hex only

    def test_file_names_cannot_escape_the_scan(self):
        for bad in ["../x.jpg", "images/../../etc/passwd", "images/../x.jpg", "/etc/passwd", "/images/a.jpg", "images//a.jpg",
                    "images/a/b.jpg", "images/.hidden.jpg", "images/..jpg", "images/a.txt", "images/a.jpg ", "images\\a.jpg",
                    "images/a.jpg\x00.png", "SESSION.JSON", "session.json/x", "scan/session.json", "images/" + "a" * 120 + ".jpg",
                    "images/a.JPG.exe", ""]:
            self.rejected(self.one(name=bad), 400)
        c, r = self.create({"images/Ok-1_a.b.JPG": b"x" * 5, "images/p.png": b"y" * 5})
        self.assertEqual(c, 201, r)

    def test_duplicates_and_limits(self):
        e = json.loads(self.one())["files"][0]
        self.rejected(json.dumps({"files": [e, e]}).encode(), 400)
        many = [{"name": f"images/{i}.jpg", "size": 1, "sha256": "a" * 64} for i in range(server.MAX_FILES + 1)]
        self.rejected(json.dumps({"files": many}).encode(), 413)
        self.rejected(self.one(size=server.MAX_FILE_BYTES + 1), 413)
        self.rejected(self.one(size=10_001), 413)  # over this server's max upload (10 kB in tests)
        big = {"files": [{"name": f"images/{i}.jpg", "size": 3000, "sha256": "a" * 64} for i in range(4)]}
        self.rejected(json.dumps(big).encode(), 413)  # total over max upload
        self.rejected(b"x" * (server.MAX_MANIFEST_BYTES + 1), 413)


class Sync(Base):
    def test_create_lists_everything_missing_then_only_what_is_left(self):
        files = make_files(3)
        c, r = self.create(files)
        self.assertEqual(c, 201)
        self.assertEqual(sorted(r["missing"]), sorted(files))
        self.assertEqual((r["have"], r["total"]), (0, 4))
        self.assertEqual(r["bytes_missing"], sum(len(b) for b in files.values()))
        jid = r["id"]
        self.upload_missing(jid, files, ["session.json", "images/IMG_0002.jpg"])
        c, again = self.req(f"/scans/{jid}/manifest", "POST", manifest(files))
        again = json.loads(again)
        self.assertEqual(c, 200)
        self.assertEqual(again["missing"], ["images/IMG_0001.jpg", "images/IMG_0003.jpg"])
        self.assertEqual(again["have"], 2)
        self.assertEqual(self.scan_path(jid, "images/IMG_0002.jpg").read_bytes(), files["images/IMG_0002.jpg"])

    def test_partial_upload_then_resume(self):
        files = make_files()
        name = "images/IMG_0001.jpg"
        data = files[name]
        jid = self.create(files)[1]["id"]
        code, r = self.put_file(jid, name, data, 0, 30)
        self.assertEqual((code, r), (200, {"offset": 30, "complete": False}))
        self.assertFalse(self.scan_path(jid, name).exists())  # nothing in place until it is whole and verified
        self.assertEqual(json.loads(self.req(f"/scans/{jid}/files?name={name}")[1]), {"offset": 30, "size": len(data)})
        code, r = self.put_file(jid, name, data, 0, 10)  # client thinks nothing arrived
        self.assertEqual((code, r["offset"]), (409, 30))
        code, r = self.put_file(jid, name, data, 50, 5)  # gap
        self.assertEqual((code, r["offset"]), (409, 30))
        code, r = self.put_file(jid, name, data, 30)
        self.assertEqual((code, r["complete"]), (200, True))
        self.assertEqual(self.scan_path(jid, name).read_bytes(), data)
        self.assertEqual(list((Path(self.tmp.name) / "data" / jid / "parts").glob("*")), [])
        self.assertEqual(json.loads(self.req(f"/scans/{jid}/files?name={name}")[1])["offset"], len(data))
        code, r = self.put_file(jid, name, data)  # already complete: harmless
        self.assertEqual((code, r["complete"]), (200, True))

    def test_a_cut_connection_keeps_the_valid_prefix(self):
        files = make_files()
        name = "images/IMG_0001.jpg"
        data = files[name]
        jid = self.create(files)[1]["id"]
        conn = http.client.HTTPConnection("127.0.0.1", self.srv.server_address[1])
        conn.putrequest("PUT", f"/scans/{jid}/files?name={name}")
        conn.putheader("Upload-Offset", "0")
        conn.putheader("Content-Length", str(len(data)))
        conn.endheaders()
        conn.send(data[:25])
        time.sleep(0.2)
        conn.sock.close()
        for _ in range(50):
            off = json.loads(self.req(f"/scans/{jid}/files?name={name}")[1])["offset"]
            if off == 25:
                break
            time.sleep(0.1)
        self.assertEqual(off, 25)
        self.assertFalse(self.scan_path(jid, name).exists())
        code, r = self.put_file(jid, name, data, 25)
        self.assertEqual((code, r["complete"]), (200, True))
        self.assertEqual(self.scan_path(jid, name).read_bytes(), data)

    def test_a_retry_takes_over_from_a_connection_that_is_still_open_but_dead(self):
        # The phone lost signal or the app was killed; the server still waits on the old socket. The
        # retry must not be refused as "busy" until the 120 s timeout: the newest request wins.
        files = make_files()
        name = "images/IMG_0001.jpg"
        data = files[name]
        jid = self.create(files)[1]["id"]
        conn = http.client.HTTPConnection("127.0.0.1", self.srv.server_address[1])
        conn.putrequest("PUT", f"/scans/{jid}/files?name={name}")
        conn.putheader("Upload-Offset", "0")
        conn.putheader("Content-Length", str(len(data)))
        conn.endheaders()
        conn.send(data[:25])  # ...and then silence, socket left open
        for _ in range(50):
            off = json.loads(self.req(f"/scans/{jid}/files?name={name}")[1])["offset"]
            if off == 25:
                break
            time.sleep(0.1)
        self.assertEqual(off, 25)
        code, r = self.put_file(jid, name, data, 25)
        self.assertEqual((code, r["complete"]), (200, True))
        self.assertEqual(self.scan_path(jid, name).read_bytes(), data)
        conn.close()

    def test_the_manifest_answer_says_how_much_of_a_half_sent_file_is_already_here(self):
        files = make_files()
        name = "images/IMG_0001.jpg"
        jid = self.create(files)[1]["id"]
        self.put_file(jid, name, files[name], 0, n=25)
        code, body = self.req(f"/scans/{jid}/manifest", "POST", manifest(files))
        r = json.loads(body)
        self.assertEqual(r["partial"], {name: 25})
        self.assertIn(name, r["missing"])
        self.assertEqual(r["bytes_missing"], sum(len(b) for b in files.values()) - 25)

    def test_wrong_checksum_is_refused_and_the_file_is_not_kept(self):
        files = make_files()
        name = "images/IMG_0001.jpg"
        jid = self.create(files)[1]["id"]
        evil = b"\xff" * len(files[name])
        code, r = self.put_file(jid, name, evil)
        self.assertEqual(code, 422)
        self.assertFalse(self.scan_path(jid, name).exists())
        self.assertEqual(json.loads(self.req(f"/scans/{jid}/files?name={name}")[1])["offset"], 0)
        self.assertEqual(self.put_file(jid, name, files[name])[0], 200)

    def test_only_listed_files_and_never_outside_the_scan(self):
        jid = self.create(make_files())[1]["id"]
        for bad in ["images/other.jpg", "../evil.jpg", "images/../../evil.jpg", "/tmp/evil", "", "..%2Fevil.jpg"]:
            self.assertEqual(self.put_file(jid, bad, b"x")[0], 404, bad)
            self.assertEqual(self.req(f"/scans/{jid}/files?name={bad}")[0], 404, bad)
        self.assertEqual(self.put_file("0" * 16, "session.json", b"{}")[0], 404)
        self.assertFalse((Path(self.tmp.name) / "evil.jpg").exists())
        self.assertFalse((Path(self.tmp.name) / "data" / "evil.jpg").exists())

    def test_bytes_beyond_the_manifest_size_are_refused(self):
        files = make_files()
        name = "images/IMG_0001.jpg"
        jid = self.create(files)[1]["id"]
        self.assertEqual(self.req(f"/scans/{jid}/files?name={name}", "PUT", files[name] + b"x", {"Upload-Offset": "0"})[0], 400)
        self.assertEqual(self.req(f"/scans/{jid}/files?name={name}", "PUT", b"x", {})[0], 400)  # no offset

    def test_build_refuses_a_scan_with_missing_files(self):
        files = make_files(2)
        jid = self.create(files)[1]["id"]
        self.upload_missing(jid, files, ["session.json", "images/IMG_0001.jpg"])
        code, b = self.req(f"/scans/{jid}/build", "POST")
        self.assertEqual(code, 409)
        self.assertEqual(json.loads(b)["missing"], ["images/IMG_0002.jpg"])
        self.assertEqual(json.loads(self.req(f"/jobs/{jid}")[1])["status"], "uploading")
        self.upload_missing(jid, files, ["images/IMG_0002.jpg"])
        self.assertEqual(self.req(f"/scans/{jid}/build", "POST")[0], 202)
        self.assertEqual(self.wait(jid, {"done", "failed"})["status"], "done")
        self.assertEqual(self.req("/scans/0123456789abcdef/build", "POST")[0], 404)
        self.assertEqual(self.req(f"/scans/{jid}/build?quality=ultra", "POST")[0], 400)

    def test_the_worker_never_builds_a_partial_scan(self):
        store = self.srv.RequestHandlerClass.store
        files = make_files(2)
        jid = store.new_job("low")
        seed_files(store, jid, files)
        self.scan_path(jid, "images/IMG_0002.jpg").unlink()  # lost behind the server's back
        store.enqueue(jid)
        j = self.wait(jid, {"done", "failed"})
        self.assertEqual(j["status"], "failed")
        self.assertIn("incomplete", j["error"])

    def test_add_photos_sends_only_the_new_ones_and_rebuilds(self):
        v1 = make_files(2)
        jid = self.sync(v1)
        self.assertEqual(self.wait(jid, {"done"})["status"], "done")
        v2 = {**make_files(3), "session.json": b'{"more": 1}'}  # one new photo, session.json changed
        code, b = self.req(f"/scans/{jid}/manifest", "POST", manifest(v2))
        r = json.loads(b)
        self.assertEqual(code, 200, r)
        self.assertEqual(sorted(r["missing"]), ["images/IMG_0003.jpg", "session.json"])
        self.assertEqual(r["have"], 2)
        # the finished model stays available while the new photos travel
        self.assertEqual(json.loads(self.req(f"/jobs/{jid}")[1])["status"], "done")
        self.assertEqual(self.req(f"/scans/{jid}/build", "POST")[0], 409)
        self.upload_missing(jid, v2, r["missing"])
        self.assertEqual(self.req(f"/scans/{jid}/build", "POST")[0], 202)
        self.assertEqual(self.wait(jid, {"done"})["status"], "done")
        inputs = (Path(self.tmp.name) / "data" / jid / "work" / "inputs.txt").read_text()
        self.assertEqual(inputs, "IMG_0001.jpg,IMG_0002.jpg,IMG_0003.jpg+session")
        self.assertEqual(self.scan_path(jid, "session.json").read_bytes(), b'{"more": 1}')

    def test_removed_photos_do_not_linger_for_the_next_build(self):
        jid = self.sync(make_files(3))
        self.wait(jid, {"done"})
        keep = make_files(3)
        del keep["images/IMG_0002.jpg"]
        code, b = self.req(f"/scans/{jid}/manifest", "POST", manifest(keep))
        self.assertEqual(json.loads(b)["missing"], [])
        self.assertFalse(self.scan_path(jid, "images/IMG_0002.jpg").exists())
        (self.scan_path(jid, "images") / "stray.jpg").write_bytes(b"x")  # something the app never listed
        self.assertEqual(self.req(f"/scans/{jid}/manifest", "POST", manifest(keep))[0], 200)
        self.assertEqual(sorted(p.name for p in self.scan_path(jid, "images").iterdir()), ["IMG_0001.jpg", "IMG_0003.jpg"])
        self.assertEqual(self.req(f"/scans/{jid}/build", "POST")[0], 202)
        self.wait(jid, {"done"})
        inputs = (Path(self.tmp.name) / "data" / jid / "work" / "inputs.txt").read_text()
        self.assertEqual(inputs, "IMG_0001.jpg,IMG_0003.jpg+session")

    def test_a_changed_file_with_the_same_name_is_requested_again(self):
        files = make_files(1)
        jid = self.sync(files)
        self.wait(jid, {"done"})
        edited = {**files, "images/IMG_0001.jpg": b"\xff\xd8\xff" + b"new" * 20}
        r = json.loads(self.req(f"/scans/{jid}/manifest", "POST", manifest(edited))[1])
        self.assertEqual(r["missing"], ["images/IMG_0001.jpg"])
        self.assertFalse(self.scan_path(jid, "images/IMG_0001.jpg").exists())

    def test_a_scan_that_is_building_cannot_be_changed(self):
        store = self.srv.RequestHandlerClass.store
        jid = store.new_job("low")
        seed_files(store, jid, make_files())
        for status in ("queued", "running"):
            store.write(jid, status=status)
            self.assertEqual(self.req(f"/scans/{jid}/manifest", "POST", manifest(make_files(2)))[0], 409)
            self.assertEqual(self.put_file(jid, "session.json", b"{}")[0], 409)
            self.assertEqual(self.req(f"/scans/{jid}/build", "POST")[0], 409)

    def test_job_reports_how_many_photos_arrived(self):
        files = make_files(3)
        jid = self.create(files)[1]["id"]
        self.upload_missing(jid, files, ["session.json", "images/IMG_0001.jpg"])
        j = json.loads(self.req(f"/jobs/{jid}")[1])
        self.assertEqual((j["status"], j["photos_have"], j["photos_total"]), ("uploading", 1, 3))
        self.assertNotIn("built_hash", j)

    def test_quality_can_change_at_build(self):
        files = make_files()
        r = self.create(files, "low")[1]
        self.upload_missing(r["id"], files, r["missing"])
        self.req(f"/scans/{r['id']}/build?quality=check", "POST")
        self.assertEqual(self.wait(r["id"], {"done"})["quality"], "check")

    def test_state_survives_a_server_restart(self):
        files = make_files(2)
        jid = self.create(files)[1]["id"]
        self.upload_missing(jid, files, ["session.json"])
        self.put_file(jid, "images/IMG_0001.jpg", files["images/IMG_0001.jpg"], 0, 20)
        store2 = server.Store(Path(self.tmp.name) / "data", Path(self.tmp.name) / "p.py")
        self.assertEqual(store2.read(jid)["status"], "uploading")
        st = store2.sync_state(jid)
        self.assertEqual(st["missing"], ["images/IMG_0001.jpg", "images/IMG_0002.jpg"])
        self.assertEqual(store2.part_path(jid, "images/IMG_0001.jpg").stat().st_size, 20)

    def test_idle_unbuilt_scans_expire_but_recent_ones_do_not(self):
        store = self.srv.RequestHandlerClass.store
        old, fresh, finished = (self.create(make_files())[1]["id"] for _ in range(3))
        store.write(old, touched=time.time() - 2 * server.UPLOAD_TTL)
        store.write(finished, status="done", touched=time.time() - 2 * server.UPLOAD_TTL)  # built models are never expired here
        store2 = server.Store(Path(self.tmp.name) / "data", Path(self.tmp.name) / "p.py")
        self.assertIsNone(store2.read(old))
        self.assertIsNotNone(store2.read(fresh))
        self.assertIsNotNone(store2.read(finished))

    def test_disk_guard(self):
        store = self.srv.RequestHandlerClass.store
        files = make_files()
        store.free_bytes = lambda: 10
        c, r = self.create(files)
        self.assertEqual(c, 507)
        self.assertIn("disk", r["error"])
        self.assertEqual(json.loads(self.req("/jobs")[1]), [])  # nothing half-created
        store.free_bytes = lambda: 1 << 40
        jid = self.create(files)[1]["id"]
        store.free_bytes = lambda: 10
        self.assertEqual(self.put_file(jid, "images/IMG_0001.jpg", files["images/IMG_0001.jpg"])[0], 507)
        self.assertFalse(self.scan_path(jid, "images/IMG_0001.jpg").exists())
        self.assertEqual(self.req(f"/scans/{jid}/manifest", "POST", manifest(make_files(3)))[0], 507)

    def test_concurrent_writers_to_one_file_are_refused_not_corrupting(self):
        store = self.srv.RequestHandlerClass.store
        files = make_files()
        jid = self.create(files)[1]["id"]
        lock = store.file_lock(jid + "images/IMG_0001.jpg")
        with lock:
            self.assertEqual(self.put_file(jid, "images/IMG_0001.jpg", files["images/IMG_0001.jpg"])[0], 409)
        self.assertEqual(self.put_file(jid, "images/IMG_0001.jpg", files["images/IMG_0001.jpg"])[0], 200)


class Delete(Base):
    def test_delete_job(self):
        jid = self.sync(make_files())
        self.wait(jid, {"done"})
        self.assertEqual(self.req(f"/jobs/{jid}", "DELETE")[0], 200)
        self.assertEqual(self.req(f"/jobs/{jid}")[0], 404)
        self.assertFalse((Path(self.tmp.name) / "data" / jid).exists())
        self.assertEqual(self.req(f"/jobs/{jid}", "DELETE")[0], 404)
        self.assertEqual(self.req("/jobs/../x", "DELETE")[0], 404)

    def test_cannot_delete_running(self):
        store = self.srv.RequestHandlerClass.store
        jid = store.new_job("low")
        store.write(jid, status="running")
        self.assertEqual(self.req(f"/jobs/{jid}", "DELETE")[0], 409)

    def test_can_delete_partial_upload(self):
        store = self.srv.RequestHandlerClass.store
        jid = store.new_job("low")  # status=uploading
        self.assertEqual(self.req(f"/jobs/{jid}", "DELETE")[0], 200)


class Failure(Base):
    stub = STUB_FAIL

    def test_failed_job_reports_error(self):
        j = self.wait(self.sync(make_files()), {"done", "failed"})
        self.assertEqual(j["status"], "failed")
        self.assertIn("ReconstructMesh", j["error"])


class Retry(Base):
    # fails the first time (no marker file yet), succeeds afterwards
    stub = textwrap.dedent("""
        import sys
        from pathlib import Path
        work = Path(sys.argv[2]); work.mkdir(parents=True, exist_ok=True)
        marker = work / "stage_done"
        if not marker.exists():
            marker.write_text("x")
            print("FAILED: boom"); sys.exit(1)
        (work / "model.glb").write_bytes(b"glTF-stub")
    """)

    def failed_job(self):
        jid = self.sync(make_files())
        self.assertEqual(self.wait(jid, {"done", "failed"})["status"], "failed")
        return jid

    def test_retry_continues_and_succeeds(self):
        jid = self.failed_job()
        code, b = self.req(f"/jobs/{jid}/retry", "POST")
        self.assertEqual((code, json.loads(b)["id"]), (202, jid))
        j = self.wait(jid, {"done", "failed"})
        self.assertEqual(j["status"], "done", j)
        self.assertIsNone(j["error"])
        self.assertIn("=== retry (continuing) ===", self.req(f"/jobs/{jid}/log")[1].decode())

    def test_restart_wipes_work_dir(self):
        jid = self.failed_job()
        self.assertTrue((Path(self.tmp.name) / "data" / jid / "work" / "stage_done").exists())
        self.req(f"/jobs/{jid}/retry?restart=1", "POST")
        j = self.wait(jid, {"done", "failed"})
        # work was wiped, so the stub failed again as on a first run
        self.assertEqual(j["status"], "failed")
        self.assertIn("from scratch", self.req(f"/jobs/{jid}/log")[1].decode())

    def test_new_photos_start_the_build_from_scratch_but_an_unchanged_scan_continues(self):
        jid = self.failed_job()
        self.assertEqual(self.req(f"/scans/{jid}/build", "POST")[0], 202)  # same photos: finished stages are kept
        self.assertEqual(self.wait(jid, {"done", "failed"})["status"], "done")
        files = make_files(2)
        self.req(f"/scans/{jid}/manifest", "POST", manifest(files))
        self.upload_missing(jid, files, ["images/IMG_0002.jpg"])
        self.req(f"/scans/{jid}/build", "POST")
        self.assertEqual(self.wait(jid, {"done", "failed"})["status"], "failed")  # work was wiped: first-run failure again

    def test_only_failed_jobs_retry(self):
        store = self.srv.RequestHandlerClass.store
        jid = store.new_job("low")
        self.assertEqual(self.req(f"/jobs/{jid}/retry", "POST")[0], 409)  # uploading
        self.assertEqual(self.req("/jobs/0123456789abcdef/retry", "POST")[0], 404)
        store.write(jid, status="failed")
        self.assertEqual(self.req(f"/jobs/{jid}/retry", "POST")[0], 409)  # no scan files


STUB_SLOW = textwrap.dedent("""
    import subprocess, sys, time
    from pathlib import Path
    work = Path(sys.argv[2]); work.mkdir(parents=True, exist_ok=True)
    child = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(600)", "slowchild-marker"])
    (work / "child.pid").write_text(str(child.pid))
    print("$ colmap mapper", flush=True)
    time.sleep(600)
""")


def alive(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    try:  # a zombie still answers kill(0)
        return Path(f"/proc/{pid}/stat").read_text().split(")")[-1].split()[0] != "Z"
    except OSError:
        return False


class Orphans(unittest.TestCase):
    """A restart must never leave the old pipeline running next to the re-queued one."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.t = Path(self.tmp.name)
        (self.t / "p.py").write_text(STUB_SLOW)

    def tearDown(self):
        for st in (getattr(self, "store2", None), self.store):
            if st:
                st.stopping = True
        for j in self.store.list():
            for k in ("pid", "pgid"):
                try:
                    os.killpg(j[k], 9)
                except (OSError, KeyError, TypeError):
                    pass
        self.tmp.cleanup()

    def start_job(self):
        self.store = server.Store(self.t / "data", self.t / "p.py")
        jid = self.store.new_job("low")
        seed_files(self.store, jid, make_files())
        self.store.enqueue(jid)
        for _ in range(100):
            j = self.store.read(jid)
            if j.get("pid") and (self.store.dir(jid) / "work" / "child.pid").exists():
                return jid, j, int((self.store.dir(jid) / "work" / "child.pid").read_text())
            time.sleep(0.1)
        self.fail("pipeline did not start")

    def test_pid_is_recorded_in_its_own_group(self):
        jid, j, child = self.start_job()
        self.assertEqual(j["pgid"], j["pid"])
        self.assertTrue(alive(j["pid"]))
        self.assertTrue(self.store._is_our_pipeline(jid, j["pid"]))
        self.assertFalse(self.store._is_our_pipeline(jid, os.getpid()))  # pid reuse guard
        self.assertFalse(self.store._is_our_pipeline("0" * 16, j["pid"]))

    def test_shutdown_kills_the_pipeline_and_its_children_and_requeues(self):
        jid, j, child = self.start_job()
        self.store.shutdown()
        time.sleep(0.5)
        self.assertFalse(alive(j["pid"]))
        self.assertFalse(alive(child))
        after = self.store.read(jid)
        self.assertEqual(after["status"], "queued")
        self.assertIsNone(after["pid"])

    def test_recovery_kills_a_surviving_old_pipeline_before_requeueing(self):
        jid, j, child = self.start_job()
        # simulate a hard restart: the old server is gone but its pipeline lives on, job.json says running
        self.store.stopping = True
        self.store2 = server.Store(self.t / "data", self.t / "p.py")
        time.sleep(0.5)
        self.assertFalse(alive(j["pid"]))
        self.assertFalse(alive(child))
        j2 = self.store2.read(jid)
        self.assertNotEqual(j2.get("pid"), j["pid"])  # re-queued and (at most) restarted exactly once
        self.store2.shutdown()

    def test_recovery_never_kills_an_unrelated_process_with_a_reused_pid(self):
        bystander = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(60)"], start_new_session=True)
        try:
            jid = "ab" * 8
            (self.t / "data" / jid).mkdir(parents=True)
            (self.t / "data" / jid / "job.json").write_text(json.dumps(
                {"id": jid, "status": "running", "quality": "low", "created": time.time(),
                 "pid": bystander.pid, "pgid": bystander.pid}))
            self.store = server.Store(self.t / "data", self.t / "p.py")
            time.sleep(0.5)
            self.assertIsNone(bystander.poll())  # still running
        finally:
            bystander.kill()
            bystander.wait()


class Eta(unittest.TestCase):
    H = [{"quality": "low", "photos": 10, "stages": [["colmap mapper", 20], ["DensifyPointCloud", 100], ["TextureMesh", 40]]},
         {"quality": "low", "photos": 20, "stages": [["colmap mapper", 44], ["DensifyPointCloud", 190], ["TextureMesh", 90]]},
         {"quality": "high", "photos": 10, "stages": [["colmap mapper", 500]]}]

    def test_scales_with_photos_and_sums_later_stages(self):
        # per photo (upper median of two runs): mapper 2.2, densify 10, texture 4.5; 40 photos, 30 s into mapper
        left = server.estimate_remaining(self.H, "low", 40, "colmap mapper", 30)
        self.assertEqual(left, int(2.2 * 40 - 30 + 10 * 40 + 4.5 * 40))

    def test_never_negative_and_uses_only_the_same_quality(self):
        self.assertEqual(server.estimate_remaining(self.H, "low", 10, "TextureMesh", 9999), 0)
        self.assertEqual(server.estimate_remaining(self.H, "high", 10, "colmap mapper", 100), 400)

    def test_no_data_means_no_estimate(self):
        self.assertIsNone(server.estimate_remaining([], "low", 10, "colmap mapper", 0))
        self.assertIsNone(server.estimate_remaining(self.H, "medium", 10, "colmap mapper", 0))
        self.assertIsNone(server.estimate_remaining(self.H, "low", 10, "some new stage", 0))
        self.assertIsNone(server.estimate_remaining(self.H, "low", None, "colmap mapper", 0))
        self.assertIsNone(server.estimate_remaining(self.H, "low", 10, None, 0))


class Operations(Base):
    def test_history_is_kept_and_capped(self):
        store = self.srv.RequestHandlerClass.store
        for i in range(60):
            store.record_history({"quality": "low", "photos": i + 1, "stages": [["x", 1]]})
        h = store.history()
        self.assertEqual(len(h), 50)
        self.assertEqual(h[-1]["photos"], 60)
        self.assertEqual(store.list(), [])  # timings.json is not mistaken for a job

    def test_finished_job_feeds_history(self):
        self.wait(self.sync(make_files()), {"done"})
        j = json.loads(self.req("/jobs")[1])[0]
        self.assertEqual(j["photos"], 1)
        self.assertIsNone(j["eta"])

    def test_status_needs_no_token_when_open_and_reports_counts(self):
        code, b = self.req("/status")
        self.assertEqual(code, 200)
        st = json.loads(b)
        self.assertEqual(st["api"], server.API_VERSION)
        self.assertEqual(st["jobs"], 0)
        self.assertGreater(st["free_bytes"], 0)
        self.assertEqual(st["max_upload"], 10_000)
        self.assertEqual(json.loads(self.req("/health")[1])["api"], server.API_VERSION)

    def test_prune_removes_only_old_finished_jobs(self):
        store = self.srv.RequestHandlerClass.store
        now = time.time()
        for jid, status, age in [("a" * 16, "done", 40), ("b" * 16, "failed", 40), ("c" * 16, "done", 5),
                                 ("d" * 16, "running", 90), ("e" * 16, "queued", 90), ("f" * 16, "uploading", 90)]:
            store.dir(jid).mkdir(parents=True)
            store.write(jid, status=status, created=now - age * 86400, finished=now - age * 86400)
        self.assertEqual(store.prune(30), 2)
        left = {j["id"][0] for j in store.list()}
        self.assertEqual(left, set("cdef"))
        self.assertEqual(store.prune(0), 0)  # 0 = keep forever


class Auth(Base):
    token = "s3cret"

    def test_token_required(self):
        self.assertEqual(self.req("/health")[0], 200)
        self.assertEqual(self.req("/jobs")[0], 401)
        self.assertEqual(self.req("/status")[0], 401)
        jid = "0123456789abcdef"
        for method, path in [("POST", "/scans?quality=low"), ("POST", f"/scans/{jid}/manifest"), ("POST", f"/scans/{jid}/build"),
                             ("PUT", f"/scans/{jid}/files?name=session.json"), ("GET", f"/scans/{jid}/files?name=session.json"),
                             ("POST", f"/jobs/{jid}/retry"), ("DELETE", f"/jobs/{jid}")]:
            self.assertEqual(self.req(path, method, manifest(make_files()) if method != "GET" else None, {"Upload-Offset": "0"})[0], 401, path)
        self.assertEqual(self.req("/jobs", headers={"Authorization": "Bearer nope"})[0], 401)
        self.assertEqual(self.create(make_files(), headers={"Authorization": "Bearer nope"})[0], 401)
        self.assertEqual(self.req("/jobs")[0], 401)
        h = {"Authorization": "Bearer s3cret"}
        jid = self.sync(make_files(), headers=h)
        self.assertEqual(self.wait(jid, {"done", "failed"}, h)["status"], "done")


class Recovery(unittest.TestCase):
    def test_interrupted_job_requeued(self):
        with tempfile.TemporaryDirectory() as t:
            t = Path(t)
            (t / "p.py").write_text(STUB_OK)
            store = server.Store(t / "data", t / "p.py")
            jid = store.new_job("low")
            seed_files(store, jid, make_files())
            store.write(jid, status="running")
            store2 = server.Store(t / "data", t / "p.py")  # simulated restart
            for _ in range(100):
                if store2.read(jid)["status"] == "done":
                    break
                time.sleep(0.1)
            self.assertEqual(store2.read(jid)["status"], "done")

    def test_a_scan_still_being_synced_is_kept_on_restart(self):
        with tempfile.TemporaryDirectory() as t:
            t = Path(t)
            (t / "p.py").write_text(STUB_OK)
            store = server.Store(t / "data", t / "p.py")
            jid = store.new_job("low")  # status=uploading, never built
            store2 = server.Store(t / "data", t / "p.py")
            self.assertEqual(store2.read(jid)["status"], "uploading")


if __name__ == "__main__":
    unittest.main()
