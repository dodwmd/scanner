import io, json, os, subprocess, sys, tempfile, textwrap, threading, time, unittest, urllib.error, urllib.request, zipfile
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


def make_zip(images=True):
    b = io.BytesIO()
    with zipfile.ZipFile(b, "w") as z:
        z.writestr("session.json", "{}")
        if images:
            z.writestr("images/IMG_0001.jpg", b"\xff\xd8\xff")
    return b.getvalue()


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


class Flow(Base):
    def test_upload_to_model(self):
        code, b = self.req("/jobs?quality=low", "POST", make_zip())
        self.assertEqual(code, 202)
        jid = json.loads(b)["id"]
        j = self.wait(jid, {"done", "failed"})
        self.assertEqual(j["status"], "done", j)
        self.assertEqual(self.req(f"/jobs/{jid}/model.glb")[1], b"glTF-stub")
        self.assertEqual(self.req(f"/jobs/{jid}/preview.png")[0], 200)
        self.assertFalse((Path(self.tmp.name) / "data" / jid / "work" / "mvs").exists())
        self.assertEqual(len(json.loads(self.req("/jobs")[1])), 1)

    def test_small_model_and_report(self):
        _, b = self.req("/jobs?quality=low", "POST", make_zip())
        jid = json.loads(b)["id"]
        j = self.wait(jid, {"done"})
        self.assertEqual(j["small_size"], len(b"glTF-small"))
        self.assertEqual(j["report"]["used"], 8)
        self.assertEqual(self.req(f"/jobs/{jid}/model_small.glb")[1], b"glTF-small")
        self.assertEqual(j["obj_size"], 6)
        self.assertEqual(self.req(f"/jobs/{jid}/model_obj.zip")[1], b"PK-obj")
        _, b = self.req("/jobs?quality=check", "POST", make_zip())
        jid = json.loads(b)["id"]
        self.assertIsNone(self.wait(jid, {"done"}).get("small_size"))
        self.assertEqual(self.req(f"/jobs/{jid}/model_small.glb")[0], 404)
        self.assertEqual(self.req(f"/jobs/{jid}/model_obj.zip")[0], 404)

    def test_check_quality_reports_coverage(self):
        code, b = self.req("/jobs?quality=check", "POST", make_zip())
        self.assertEqual(code, 202)
        j = self.wait(json.loads(b)["id"], {"done", "failed"})
        self.assertEqual(j["status"], "done", j)
        self.assertEqual(j["coverage"]["gap_pct"], 8.0)
        code, b = self.req("/jobs?quality=low", "POST", make_zip())
        self.assertIsNone(self.wait(json.loads(b)["id"], {"done"}).get("coverage"))

    def test_bad_inputs(self):
        self.assertEqual(self.req("/jobs", "POST", b"not a zip")[0], 400)
        self.assertEqual(self.req("/jobs", "POST", make_zip(images=False))[0], 400)
        self.assertEqual(self.req("/jobs?quality=ultra", "POST", make_zip())[0], 400)
        self.assertEqual(self.req("/jobs", "POST", b"x" * 20_000)[0], 413)
        self.assertEqual(self.req("/jobs/../../etc/passwd")[0], 404)
        self.assertEqual(self.req("/jobs/0123456789abcdef")[0], 404)
        self.assertEqual(self.req("/jobs")[1], b"[]")  # rejected uploads leave nothing behind

    def test_model_before_done(self):
        jid = self.srv.RequestHandlerClass.store.new_job("low")
        self.assertEqual(self.req(f"/jobs/{jid}/model.glb")[0], 409)


class Resumable(Base):
    def start(self, data, quality="low"):
        code, b = self.req(f"/uploads?quality={quality}&size={len(data)}", "POST")
        self.assertEqual(code, 201)
        return json.loads(b)["id"]

    def put(self, jid, data, offset, n):
        return self.req(f"/uploads/{jid}", "PUT", data[offset:offset + n], {"Upload-Offset": str(offset)})

    def test_chunked_upload_to_model(self):
        data = make_zip()
        jid = self.start(data)
        mid = len(data) // 2
        self.assertEqual(json.loads(self.put(jid, data, 0, mid)[1]), {"offset": mid})
        self.assertEqual(json.loads(self.req(f"/uploads/{jid}")[1]), {"offset": mid, "size": len(data)})
        self.assertEqual(json.loads(self.req(f"/jobs/{jid}")[1])["status"], "uploading")
        code, b = self.put(jid, data, mid, len(data) - mid)
        self.assertEqual((code, json.loads(b)["complete"]), (200, True))
        self.assertEqual(self.wait(jid, {"done", "failed"})["status"], "done")
        self.assertEqual(self.req(f"/jobs/{jid}/model.glb")[1], b"glTF-stub")

    def test_offset_mismatch_reports_real_offset(self):
        data = make_zip()
        jid = self.start(data)
        self.put(jid, data, 0, 10)
        code, b = self.put(jid, data, 0, 10)  # client thinks nothing arrived
        self.assertEqual((code, json.loads(b)["offset"]), (409, 10))
        code, b = self.put(jid, data, 20, 5)  # gap
        self.assertEqual((code, json.loads(b)["offset"]), (409, 10))
        self.assertEqual(json.loads(self.put(jid, data, 10, 5)[1]), {"offset": 15})

    def test_survives_server_restart(self):
        data = make_zip()
        jid = self.start(data)
        self.put(jid, data, 0, 20)
        store2 = server.Store(Path(self.tmp.name) / "data", Path(self.tmp.name) / "p.py")
        self.assertEqual(store2.read(jid)["status"], "uploading")  # partial upload kept
        self.assertEqual((store2.dir(jid) / "scan.zip.part").stat().st_size, 20)

    def test_rejections(self):
        data = make_zip()
        self.assertEqual(self.req("/uploads?size=abc", "POST")[0], 400)
        self.assertEqual(self.req("/uploads?size=999999", "POST")[0], 413)  # over max_upload
        self.assertEqual(self.req("/uploads?size=10&quality=x", "POST")[0], 400)
        jid = self.start(data)
        self.assertEqual(self.put(jid, data + b"x" * 5, 0, len(data) + 5)[0], 400)  # exceeds declared size
        self.assertEqual(self.req("/uploads/0123456789abcdef")[0], 404)
        bad = b"not a zip at all"
        jid2 = self.start(bad)
        self.assertEqual(self.put(jid2, bad, 0, len(bad))[0], 400)
        self.assertEqual(self.req(f"/jobs/{jid2}")[0], 404)  # bad zip leaves nothing behind

    def test_stale_partial_upload_dropped_on_restart(self):
        data = make_zip()
        jid = self.start(data)
        self.srv.RequestHandlerClass.store.write(jid, created=time.time() - 2 * server.UPLOAD_TTL)
        store2 = server.Store(Path(self.tmp.name) / "data", Path(self.tmp.name) / "p.py")
        self.assertIsNone(store2.read(jid))


class Delete(Base):
    def test_delete_job(self):
        jid = json.loads(self.req("/jobs", "POST", make_zip())[1])["id"]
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
        jid = json.loads(self.req("/jobs", "POST", make_zip())[1])["id"]
        j = self.wait(jid, {"done", "failed"})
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
        jid = json.loads(self.req("/jobs", "POST", make_zip())[1])["id"]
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

    def test_only_failed_jobs_retry(self):
        store = self.srv.RequestHandlerClass.store
        jid = store.new_job("low")
        self.assertEqual(self.req(f"/jobs/{jid}/retry", "POST")[0], 409)  # uploading
        self.assertEqual(self.req("/jobs/0123456789abcdef/retry", "POST")[0], 404)
        store.write(jid, status="failed")
        self.assertEqual(self.req(f"/jobs/{jid}/retry", "POST")[0], 409)  # no scan.zip left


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
        (self.store.dir(jid) / "scan.zip").write_bytes(make_zip())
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
            (self.t / "data" / jid / "scan.zip").write_bytes(make_zip())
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
        _, b = self.req("/jobs?quality=low", "POST", make_zip())
        self.wait(json.loads(b)["id"], {"done"})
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

    def test_upload_refused_when_the_disk_is_nearly_full(self):
        store = self.srv.RequestHandlerClass.store
        store.free_bytes = lambda: 10
        code, b = self.req("/jobs?quality=low", "POST", make_zip())
        self.assertEqual(code, 507)
        self.assertIn("disk", json.loads(b)["error"])
        self.assertEqual(self.req("/jobs")[0], 200)
        self.assertEqual(json.loads(self.req("/jobs")[1]), [])  # nothing half-created


class Auth(Base):
    token = "s3cret"

    def test_token_required(self):
        self.assertEqual(self.req("/health")[0], 200)
        self.assertEqual(self.req("/jobs")[0], 401)
        self.assertEqual(self.req("/status")[0], 401)
        self.assertEqual(self.req("/jobs", "POST", make_zip())[0], 401)
        self.assertEqual(self.req("/jobs/0123456789abcdef/retry", "POST")[0], 401)
        self.assertEqual(self.req("/jobs", headers={"Authorization": "Bearer nope"})[0], 401)
        h = {"Authorization": "Bearer s3cret"}
        code, b = self.req("/jobs", "POST", make_zip(), h)
        self.assertEqual(code, 202)
        self.assertEqual(self.wait(json.loads(b)["id"], {"done", "failed"}, h)["status"], "done")


class Recovery(unittest.TestCase):
    def test_interrupted_job_requeued(self):
        with tempfile.TemporaryDirectory() as t:
            t = Path(t)
            (t / "p.py").write_text(STUB_OK)
            store = server.Store(t / "data", t / "p.py")
            jid = store.new_job("low")
            (store.dir(jid) / "scan.zip").write_bytes(make_zip())
            store.write(jid, status="running")
            store2 = server.Store(t / "data", t / "p.py")  # simulated restart
            for _ in range(100):
                if store2.read(jid)["status"] == "done":
                    break
                time.sleep(0.1)
            self.assertEqual(store2.read(jid)["status"], "done")

    def test_unfinished_upload_discarded_on_restart(self):
        with tempfile.TemporaryDirectory() as t:
            t = Path(t)
            (t / "p.py").write_text(STUB_OK)
            store = server.Store(t / "data", t / "p.py")
            jid = store.new_job("low")  # status=uploading, never completed
            store2 = server.Store(t / "data", t / "p.py")
            self.assertIsNone(store2.read(jid))
            self.assertFalse(store2.dir(jid).exists())


if __name__ == "__main__":
    unittest.main()
