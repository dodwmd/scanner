import io, json, sys, tempfile, textwrap, threading, time, unittest, urllib.error, urllib.request, zipfile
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


class Failure(Base):
    stub = STUB_FAIL

    def test_failed_job_reports_error(self):
        jid = json.loads(self.req("/jobs", "POST", make_zip())[1])["id"]
        j = self.wait(jid, {"done", "failed"})
        self.assertEqual(j["status"], "failed")
        self.assertIn("ReconstructMesh", j["error"])


class Auth(Base):
    token = "s3cret"

    def test_token_required(self):
        self.assertEqual(self.req("/health")[0], 200)
        self.assertEqual(self.req("/jobs")[0], 401)
        self.assertEqual(self.req("/jobs", "POST", make_zip())[0], 401)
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
