import os
from contextlib import redirect_stderr
from io import StringIO
import tempfile
import unittest
from pathlib import Path

from scripts.global_instructions import install


ROOT = Path(__file__).resolve().parents[1]
TEMPLATE = ROOT / ".claude/CLAUDE.md"
RULES = b"<!-- PROJECT-RULES-START -->\nshared rule\n<!-- PROJECT-RULES-END -->\n"
OLD = b"<!-- D-EPCT-START -->\nold TaskCreate requirement\n<!-- D-EPCT-END -->\n"
LEGACY = (
    b"# Agent Instructions\n\n"
    b"<!-- Auto-generated from ~/.claude/CLAUDE.md by Skillz-Claude installer. -->\n"
    b"<!-- Edit ~/.claude/CLAUDE.md and re-run `./install.sh update codex` to update. -->\n\n"
)


class GlobalInstructionsTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        home = Path(temporary.name)
        self.personal = home / "CLAUDE.md"
        self.personal.write_bytes(RULES + OLD)
        self.target = home / "AGENTS.md"

    def update(self):
        install("codex", self.target, TEMPLATE, self.personal)
        return self.target.read_bytes()

    def test_migrates_legacy_missing_first_marker_and_updates_shared_rules(self):
        legacy = b"native preface\n" + LEGACY + RULES.split(b"\n", 1)[1] + OLD + b"local suffix"
        self.target.write_bytes(legacy)
        os.chmod(self.target, 0o640)
        self.personal.write_bytes(b"# New title after legacy install\n" + RULES + OLD)
        first = self.update()
        self.assertIn(b"native preface", first)
        self.assertIn(b"local suffix", first)
        self.assertNotIn(b"TaskCreate", first)
        self.assertEqual(first.count(RULES), 1)
        self.assertEqual(self.target.stat().st_mode & 0o777, 0o640)
        self.assertEqual(self.target.with_suffix(".md.pre-skillz-profile").read_bytes(), legacy)
        self.personal.write_bytes(RULES.replace(b"shared rule", b"new rule") + OLD)
        second = self.update()
        self.assertIn(b"new rule", second)
        self.assertNotIn(b"shared rule", second)
        self.assertEqual(second, self.update())

    def test_native_override_survives_without_importing_private_notes(self):
        local = RULES.replace(b"shared rule", b"provider preference")
        self.target.write_bytes(local + b"my own footer")
        self.personal.write_bytes(RULES + b"private Claude note")
        result = self.update()
        self.assertTrue(result.startswith(local + b"my own footer"))
        self.assertNotIn(b"shared rule", result)
        self.assertNotIn(b"private Claude note", result)
        self.assertEqual(result, self.update())

    def test_local_portly_wins_over_portly_nested_in_shared_project_rules(self):
        portly = b"<!-- portly:managed-rule:start -->\ncommon server\n<!-- portly:managed-rule:end -->\n"
        self.personal.write_bytes(RULES.replace(b"shared rule\n", b"shared rule\n" + portly))
        self.target.write_bytes(portly.replace(b"common server", b"local server"))
        result = self.update()
        self.assertIn(b"shared rule", result)
        self.assertIn(b"local server", result)
        self.assertNotIn(b"common server", result)
        self.assertEqual(result, self.update())

    def test_legacy_override_is_reported_and_survives_two_updates(self):
        legacy_rules = RULES.replace(b"shared rule", b"previous rule")
        self.target.write_bytes(LEGACY + legacy_rules + OLD)
        diagnostic = StringIO()
        with redirect_stderr(diagnostic):
            result = self.update()
        self.assertIn("kept local PROJECT-RULES-START", diagnostic.getvalue())
        self.assertIn(b"previous rule", result)
        self.assertNotIn(b"shared rule", result)
        self.assertEqual(result, self.update())

    def test_incomplete_managed_section_is_left_intact(self):
        original = b"<!-- SKILLZ-PROFILE-START -->\nlocal rule\n"
        self.target.write_bytes(original)
        with self.assertRaisesRegex(ValueError, "ambiguous"):
            self.update()
        self.assertEqual(self.target.read_bytes(), original)

    def test_user_owned_symlink_is_preserved(self):
        linked = self.target.with_suffix(".dotfile")
        linked.write_bytes(b"native rules")
        self.target.symlink_to(linked)
        self.assertEqual(self.update(), b"native rules")
        self.assertTrue(self.target.is_symlink())
