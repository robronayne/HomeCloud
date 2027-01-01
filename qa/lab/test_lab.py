"""Tests of the test page that need no Docker: python3 -m unittest discover qa/lab"""
import pathlib, re, subprocess, sys, types, unittest
from unittest.mock import patch

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import lab, scenarios

HELM = HERE.parent.parent / "cluster/helm"


class Scenarios(unittest.TestCase):
    def test_every_alert_has_a_scenario_or_a_reason(self):
        rules = [HELM / "prometheus/files/alerts.yaml", *(HELM / "loki/files").glob("*.y*ml")]
        alerts = {name for file in rules for name in re.findall(r"- alert: (\w+)", file.read_text())}
        here = {s["alert"][0] for s in scenarios.SCENARIOS}
        reasons = {name for names, _ in scenarios.NOT_HERE for name in names.split(", ")}
        self.assertEqual(alerts, here | reasons)
        self.assertFalse(here & reasons)

    def test_every_step_is_for_a_known_place(self):
        places = {"control", "internet", "laptop", "master", "worker1", "worker2", "postgres", "vm", "plug:postgres", "plug:master", "plug:worker2"}
        for s in scenarios.SCENARIOS:
            for where, text in s["start"] + s["undo"] + (s["fix"][1] if "fix" in s else []):
                self.assertIn(where, places, s["id"])
                self.assertTrue(text)


class Guards(unittest.TestCase):
    def setUp(self):
        lab.trusted.clear()

    def test_refuses_a_container_of_another_project(self):
        with patch("subprocess.run", return_value=subprocess.CompletedProcess([], 0, "other/postgres\n", "")) as run:
            with self.assertRaises(RuntimeError):
                lab.run("postgres", "true")
            self.assertEqual([call.args[0][:2] for call in run.call_args_list], [["docker", "inspect"]])

    def post(self, **headers):
        said = []
        page = types.SimpleNamespace(headers=headers, path="/api/start/exporter", answer=lambda body, code=200: said.append(code))
        with patch.object(lab, "lab", types.SimpleNamespace(do=lambda *_: None), create=True):
            lab.Page.do_POST(page)
        return said[0]

    def test_other_websites_cannot_press_a_button(self):
        self.assertEqual(self.post(Host="localhost:3500"), 403)
        self.assertEqual(self.post(**{"Host": "evil.example", "X-QA-Lab": "yes"}), 403)
        self.assertEqual(self.post(**{"Host": "localhost:3500", "X-QA-Lab": "yes"}), 200)


if __name__ == "__main__":
    unittest.main()
