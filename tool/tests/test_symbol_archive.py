import importlib.util
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import zipfile

spec = importlib.util.spec_from_file_location('symbol_archive', Path(__file__).parents[1] / 'archive-symbols.py')
symbols = importlib.util.module_from_spec(spec)
spec.loader.exec_module(symbols)


class SymbolArchiveTests(unittest.TestCase):
    def test_matching_symbols_and_binary_hashes_are_separate_from_runtime(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / 'pubspec.yaml').write_text('description: 星链客户端\nversion: 2.6.0+260\n', encoding='utf-8')
            runtime = root / 'build/windows/x64/runner/Release'
            runtime.mkdir(parents=True)
            (runtime / 'asterlink.exe').write_bytes(b'binary')
            pdb = root / 'build/windows/x64/runner/symbols/Release/asterlink.pdb'
            pdb.parent.mkdir(parents=True)
            pdb.write_bytes(b'symbols')
            dart = root / 'build/symbols/windows-x64/app.windows-x64.symbols'
            dart.parent.mkdir(parents=True)
            dart.write_bytes(b'dart-symbols')
            with patch.object(symbols.subprocess, 'check_output', side_effect=['a' * 40, '']):
                output = symbols.archive(root, 'windows')
            with zipfile.ZipFile(output) as archive:
                metadata = json.loads(archive.read('build.json'))
                self.assertIn('symbols/windows-x64/app.windows-x64.symbols', archive.namelist())
                self.assertEqual(metadata['commit'], 'a' * 40)
                self.assertEqual(metadata['binaries']['windows/x64/runner/Release/asterlink.exe'], symbols.sha256(runtime / 'asterlink.exe'))
                self.assertNotIn('windows/x64/runner/Release/asterlink.exe', archive.namelist())
                self.assertIn('windows/x64/runner/symbols/Release/asterlink.pdb', archive.namelist())

    def test_missing_symbols_fail_instead_of_publishing_an_empty_archive(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / 'pubspec.yaml').write_text('version: 2.6.0+260\n')
            with self.assertRaisesRegex(ValueError, 'No ios symbols'):
                symbols.archive(root, 'ios', 'arm64')

    def test_native_symbols_without_dart_symbols_cannot_claim_complete_archive(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / 'pubspec.yaml').write_text('version: 2.6.0+260\n')
            native = root / 'build/windows/x64/runner/symbols/app.pdb'
            native.parent.mkdir(parents=True)
            native.write_bytes(b'fixture')
            with self.assertRaisesRegex(ValueError, 'Dart symbols are missing'):
                symbols.archive(root, 'windows')

    def test_dart_symbols_without_native_symbols_cannot_hide_native_build_failure(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / 'pubspec.yaml').write_text('version: 2.6.0+260\n')
            dart = root / 'build/symbols/android-arm64/app.android-arm64.symbols'
            dart.parent.mkdir(parents=True)
            dart.write_bytes(b'fixture')
            with self.assertRaisesRegex(ValueError, 'native symbols are required'):
                symbols.archive(root, 'android')
