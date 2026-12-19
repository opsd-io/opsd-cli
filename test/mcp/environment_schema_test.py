"""Cross-check the packaged manifest contract against an independent validator."""

import copy
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

from jsonschema import Draft202012Validator
from mcp_protocol_test import APP_ROOT
from mcp_tool_execution_test import write_workspace


class EnvironmentSchemaTest(unittest.TestCase):
    def test_schema_and_cli_accept_the_same_structural_fixtures(self):
        schema = json.loads((APP_ROOT / "lib/opsd/manifest/environment-v2alpha1.json").read_text())
        Draft202012Validator.check_schema(schema)
        validator = Draft202012Validator(schema)
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            write_workspace(root)
            ruby = os.environ.get("RUBY_BIN", "ruby")
            valid = json.loads(subprocess.check_output([
                ruby, "-ryaml", "-rjson", "-e", "puts JSON.generate(YAML.load_file(ARGV[0]))", root / "valid.yaml"
            ]))
            valid["spec"]["compute_groups"][0]["lifecycle"] = {"prevent_destroy": False}
            fixtures = [(valid, None), (False, "root document"), (None, "root document"), ([], "root document")]
            for keys, value in [
                (["spec", "compute_groups", 0, "port"], 65536),
                (["spec", "compute_groups", 0, "exposure"], {"ports": [65536]}),
                (["spec", "load_balancers"], [{"id": "web", "visibility": "public", "protocol": "http",
                                              "port": 80, "target_port": 65536}]),
                (["spec", "load_balancers"], [{"id": "web", "visibility": "public", "forwarding_rules": [
                    {"entry_protocol": "tcp", "entry_port": 65536, "target_protocol": "tcp", "target_port": 80}
                ]}]),
                (["metadata", "environment"], 123),
                (["metadata", "tags", 0], False),
                (["metadata", "labels", "team"], []),
                (["spec", "compute_groups", 0, "config", "node_pool_name"], {}),
                (["spec", "compute_groups", 0, "lifecycle", "prevent_destroy"], "false"),
                (["spec", "databases"], [{"id": "db", "engine": "postgres", "profile": "p",
                                         "config": {"database_name": False}}]),
            ]:
                bad = copy.deepcopy(valid)
                cursor = bad
                for key in keys[:-1]:
                    cursor = cursor[key]
                cursor[keys[-1]] = value
                fixtures.append((bad, str(keys[-1])))
            for document, field in fixtures:
                with self.subTest(field=field):
                    self.assertEqual(field is None, validator.is_valid(document))
                    path = root / "fixture.yaml"
                    path.write_text(json.dumps(document))
                    proc = subprocess.run(
                        [APP_ROOT / "bin/opsd", "validate", "manifest", path], cwd=root,
                        env=dict(os.environ, OPSD_WORKSPACE_ROOT=str(root), OPSD_MODULES_OFFLINE="1"),
                        capture_output=True, text=True, timeout=10,
                    )
                    self.assertEqual(0 if field is None else 1, proc.returncode, proc.stderr)
                    if field is not None:
                        self.assertIn("tags[0]" if field == "0" else field, proc.stderr)
