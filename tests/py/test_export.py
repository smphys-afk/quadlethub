"""Tests for tools/export-draft. Run: python3 -m unittest discover -s tests/py"""
import os
import subprocess
import sys
import tempfile
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
FIX = os.path.join(ROOT, "tests", "fixtures", "homelab")
TOOL = os.path.join(ROOT, "tools", "export-draft")


def export(out, *extra):
    return subprocess.run(
        [sys.executable, TOOL, "--source", FIX, "--map", os.path.join(FIX, "export-map.tsv"),
         "--app", "demo", "--units", "demo", "--out", out, *extra],
        capture_output=True, text=True)


class ExportTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.out = os.path.join(self.tmp.name, "catalog", "demo")
        self.r = export(self.out)
        self.assertEqual(self.r.returncode, 0, self.r.stderr)

    def tearDown(self):
        self.tmp.cleanup()

    def read(self, name):
        with open(os.path.join(self.out, name), encoding="utf-8") as f:
            return f.read()

    def test_container_rewrites(self):
        c = self.read("demo.container")
        self.assertIn("Environment=TZ={{tz}}", c)
        self.assertIn("Secret=demo_db_pass,type=env,target=DB_PASSWORD", c)
        self.assertIn("{{^traefik}}\nPublishPort={{port}}:8080\n{{/traefik}}", c)
        self.assertIn("PodmanArgs=--memory={{mem}} --pids-limit=100", c)
        self.assertNotIn("newt-net", c)
        self.assertIn("Environment=BASE_URL=https://{{subdomain}}.{{domain}}.duckdns.org", c)
        self.assertIn("Volume={{media_path}}:/media:ro", c)

    def test_static_config_becomes_todo(self):
        c = self.read("demo.container")
        self.assertNotIn("%h/", c)
        self.assertIn("# TODO-STATIC-CONFIG: /etc/demo/config.yml", c)

    def test_siblings_copied_route_not(self):
        self.assertTrue(os.path.exists(os.path.join(self.out, "demo.network")))
        self.assertTrue(os.path.exists(os.path.join(self.out, "demo-data.volume")))
        self.assertEqual(sorted(os.listdir(self.out)),
                         ["app.yaml", "demo-data.volume", "demo.container", "demo.network"])

    def test_draft_app_yaml(self):
        y = self.read("app.yaml")
        for key in ["id:", "name:", "description:", "category:", "upstream:", "arch:", "service:", "port:",
                    "extra_ports:", "mem:", "min_ram_mb:", "requires_https:", "health:", "secrets:", "fields:",
                    "members:", "files:", "hidden:"]:
            self.assertIn("\n" + key if key != "id:" else key, y)
        self.assertIn("hidden: true", y)
        self.assertIn("mem: 256m", y)
        self.assertIn("container: 8080", y)
        self.assertIn("{name: db_pass, generate: 32}", y)
        self.assertIn("TODO", y)

    def test_checklist(self):
        out = self.r.stdout
        self.assertIn("AddCapability=CHOWN", out)
        self.assertIn("Secret=", out)
        self.assertIn("bind mount", out)
        self.assertIn("comment", out)
        self.assertIn("image digest", out)
        self.assertIn("{{media_path}}", out)  # a map placeholder that needs an app field

    def test_refuses_existing_out(self):
        r = export(self.out)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("exists", r.stderr)


class SafetyTest(unittest.TestCase):
    def test_bad_names_rejected(self):
        with tempfile.TemporaryDirectory() as t:
            for bad in [["--units", "../demo"], ["--app", "../x"]]:
                args = [sys.executable, TOOL, "--source", FIX, "--map", os.path.join(FIX, "export-map.tsv"),
                        "--app", "demo", "--units", "demo", "--out", os.path.join(t, "o")]
                i = args.index(bad[0])
                args[i + 1] = bad[1]
                r = subprocess.run(args, capture_output=True, text=True)
                self.assertNotEqual(r.returncode, 0)
                self.assertFalse(os.path.exists(os.path.join(t, "o")))


if __name__ == "__main__":
    unittest.main()
