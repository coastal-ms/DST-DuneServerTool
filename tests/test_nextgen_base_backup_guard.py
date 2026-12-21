from pathlib import Path
import sys
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import Mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "nextgen" / "runtime"))
import base_backup_guard as guard


class NextGenBaseBackupGuardTests(unittest.TestCase):
    def test_round_trip_preserves_unrelated_function_text(self):
        for column, operator in (("a.state", "<>"), ("s.state", "IS DISTINCT FROM")):
            with self.subTest(column=column, operator=operator):
                stock = f"WHERE a.partition_id = $1\n    AND {column} {operator} 'VehicleRecovery'\n    AND condition;\n"
                protected = guard.edit(stock, True)
                self.assertIn(f"{column} {operator} 'BaseBackup'{guard.MARKER}", protected)
                self.assertEqual(guard.edit(protected, True), protected)
                self.assertEqual(guard.edit(protected, False), stock)

    def test_rejects_unknown_and_ambiguous_functions_before_writing(self):
        anchor = "    AND a.state <> 'VehicleRecovery'\n"
        for definition in ("SELECT 1;", anchor + anchor):
            with self.subTest(definition=definition), TemporaryDirectory() as directory:
                query = Mock(return_value=definition.encode().hex())
                with self.assertRaisesRegex(ValueError, "unique supported VehicleRecovery"):
                    guard.change(Path(directory), query, True)
                query.assert_called_once_with(guard.FIND_DEFINITION)
                self.assertFalse(guard.preference(Path(directory)))

    def test_off_preserves_preexisting_non_dst_protection(self):
        definition = "    AND a.state <> 'VehicleRecovery'\n    AND a.state <> 'BaseBackup'\n"
        with self.assertRaisesRegex(ValueError, "existing rule"):
            guard.edit(definition, False)
        self.assertEqual(guard.edit(definition, True), definition)

    def test_unavailable_database_keeps_user_preference_visible(self):
        with TemporaryDirectory() as directory:
            private = Path(directory)
            (private / "base-backup-guard.json").write_text('{"enabled": true}', encoding="utf-8")
            self.assertEqual(guard.state(private), {
                "ok": True, "available": False, "enabled": True, "functionFound": False, "applied": False,
            })
