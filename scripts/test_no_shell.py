#!/usr/bin/env python3
"""test_no_shell — court: no shell=True in the gate-runner scripts (V2611-1011).

AST court over dod_check.py, witness_all.py, acceptance_gates.py, quiet_check.py
(any subprocess-style call with a `shell` keyword that is not literal False
fails) plus unit tests of the real split_gate / classify refusal paths.
acceptance_gates.py executes its gates at import, so it is scanned, never imported.

Run: python3 -m unittest scripts/test_no_shell.py   (or python3 scripts/test_no_shell.py)
"""
import ast
import os
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

SCRIPTS = ("dod_check.py", "witness_all.py", "acceptance_gates.py", "quiet_check.py")

import dod_check  # noqa: E402
import witness_all  # noqa: E402


def shell_offenders(path):
    with open(path, encoding="utf-8") as f:
        tree = ast.parse(f.read(), filename=path)
    bad = []
    for node in ast.walk(tree):
        if isinstance(node, ast.Call):
            for kw in node.keywords:
                if kw.arg == "shell" and not (
                        isinstance(kw.value, ast.Constant) and kw.value.value is False):
                    bad.append("%s:%d shell=%s" % (os.path.basename(path), node.lineno,
                                                   ast.unparse(kw.value)))
                if kw.arg is None:  # **kwargs: only a literal dict without 'shell' is safe
                    v = kw.value
                    safe = isinstance(v, ast.Dict) and all(
                        isinstance(k, ast.Constant) and k.value != "shell" for k in v.keys)
                    if not safe:
                        bad.append("%s:%d **%s" % (os.path.basename(path), node.lineno,
                                                   ast.unparse(v)))
            fn = node.func
            name = fn.attr if isinstance(fn, ast.Attribute) else getattr(fn, "id", "")
            if name in ("system", "popen", "getoutput", "getstatusoutput"):
                bad.append("%s:%d %s" % (os.path.basename(path), node.lineno, name))
    return bad


class AstCourt(unittest.TestCase):
    def test_no_shell_true_in_scripts(self):
        offenders = []
        for s in SCRIPTS:
            p = os.path.join(HERE, s)
            self.assertTrue(os.path.exists(p), "missing script %s" % s)
            offenders += shell_offenders(p)
        self.assertEqual(offenders, [])

    def test_court_is_not_vacuous(self):
        # the detector must flag a real shell=True call on a real temp file
        import tempfile
        injections = (
            "import subprocess\nsubprocess.run('true', shell=True)\n",
            "import subprocess\nopts = {}\nsubprocess.run(['true'], **opts)\n",
            "import os\nos.system('true')\n",
            "from os import system\nsystem('true')\n",
            "import subprocess\nsubprocess.getoutput('true')\n",
        )
        for src in injections:
            with tempfile.NamedTemporaryFile("w", suffix=".py", delete=False) as f:
                f.write(src)
                tmp = f.name
            try:
                self.assertEqual(len(shell_offenders(tmp)), 1, src)
            finally:
                os.unlink(tmp)

    def test_literal_kwargs_without_shell_is_clean(self):
        import tempfile
        with tempfile.NamedTemporaryFile("w", suffix=".py", delete=False) as f:
            f.write("import subprocess\nsubprocess.run(['true'], **{'timeout': 5})\n")
            tmp = f.name
        try:
            self.assertEqual(shell_offenders(tmp), [])
        finally:
            os.unlink(tmp)


class SplitGate(unittest.TestCase):
    def test_chain_and_cd(self):
        segs = dod_check.split_gate("cd posh && go test ./cmd/andon/... -count=1")
        self.assertEqual(segs[0][0], ["cd", "posh"])
        self.assertEqual(segs[1][0], ["go", "test", "./cmd/andon/...", "-count=1"])

    def test_quotes_and_env(self):
        segs = dod_check.split_gate("FOO=bar go test -run 'TestImport' -count=1")
        self.assertEqual(segs[0][1], {"FOO": "bar"})
        self.assertEqual(segs[0][0], ["go", "test", "-run", "TestImport", "-count=1"])

    def test_refuses_metachars(self):
        for g in ("a | b", "a; b", "echo $HOME", "echo `x`", "a > f", "a < f",
                  "a & b", "a && ", "a && && b"):
            with self.assertRaises(dod_check.GateRefused, msg=g):
                dod_check.split_gate(g)

    def test_run_gate_typed_fail_on_refusal(self):
        v, detail = dod_check.run_gate({"gate": "echo hi | cat", "status": "alive"}, 10)
        self.assertEqual(v, "FAIL")
        self.assertIn("refused", detail)

    def test_run_gate_real_exec_and_cd_semantics(self):
        ok = dod_check.run_gate({"gate": "cd scripts && test -f dod_check.py",
                                 "status": "alive"}, 30)
        self.assertEqual(ok[0], "PASS")
        bad = dod_check.run_gate({"gate": "test -f scripts/dod_check.py && test -f nope.xyz",
                                  "status": "alive"}, 30)
        self.assertEqual(bad[0], "FAIL")

    def test_exit3_maps_to_skip(self):
        v, _ = dod_check.run_gate({"gate": "python3 -c 'raise SystemExit(3)'",
                                   "status": "alive"}, 30)
        self.assertEqual(v, "SKIP")


class Classify(unittest.TestCase):
    def test_readonly_pipeline_segments(self):
        cls, segs = witness_all.classify("cat README.md | wc -l")
        self.assertEqual(cls, "readonly")
        self.assertEqual(segs, [["cat", "README.md"], ["wc", "-l"]])

    def test_quoted_pipe_is_literal(self):
        cls, segs = witness_all.classify("grep -E 'a|b' README.md")
        self.assertEqual(cls, "readonly")
        self.assertEqual(segs, [["grep", "-E", "a|b", "README.md"]])

    def test_refusals(self):
        for c in ("cat a; rm b", "cat a > out", "cat a < b", "cat $(x)", "cat `x`",
                  "cat $HOME", "cat a && cat b", "cat a | python3 x.py", "cat a |",
                  "cat a & cat b"):
            cls, why = witness_all.classify(c)
            self.assertIsNone(cls, c)
            self.assertTrue(why, c)

    def test_unquoted_glob_brace_tilde_refused(self):
        for c in ("cat docs/*.md", "cat a?.md", "cat [ab].md", "cat a.{md,txt}",
                  "cat ~/x", "grep foo scripts/*.py | wc -l"):
            cls, why = witness_all.classify(c)
            self.assertIsNone(cls, c)
            self.assertIn("glob/brace/tilde expansion needs a shell", why, c)

    def test_quoted_glob_chars_pass(self):
        for c in ("grep -E 'a*' README.md", 'grep "a?b" README.md',
                  "grep '[ab]' README.md", "grep '{x}' README.md", "grep 'a~b' README.md"):
            cls, _ = witness_all.classify(c)
            self.assertEqual(cls, "readonly", c)

    def test_pipeline_runs_for_real(self):
        proc = witness_all.run_pipeline([["cat", "scripts/test_no_shell.py"], ["wc", "-l"]])
        self.assertEqual(proc.returncode, 0)
        self.assertGreater(int(proc.stdout.strip()), 10)


if __name__ == "__main__":
    unittest.main()
