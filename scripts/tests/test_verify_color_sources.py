"""Positive and negative controls for scripts/verify-color-sources.py.

Run: python3 -m unittest scripts/tests/test_verify_color_sources.py
"""

from __future__ import annotations

import importlib.util
import unittest
from pathlib import Path

_PATH = Path(__file__).resolve().parents[1] / "verify-color-sources.py"
_SPEC = importlib.util.spec_from_file_location("verify_color_sources", _PATH)
gate = importlib.util.module_from_spec(_SPEC)
assert _SPEC.loader is not None
_SPEC.loader.exec_module(gate)


def checks(text: str, rust: bool = False) -> dict[str, int]:
    return {check: len(rows) for check, rows in gate.hits(text, rust).items()}


class SwiftLiterals(unittest.TestCase):
    def test_numeric_initialisers_count(self) -> None:
        text = "\n".join(
            [
                "let a = NSColor(hex: 0xB6D07C)",
                "let b = Color(red: 0.36, green: 0.42, blue: 0.24)",
                "let c = CGColor(srgbRed: 0.95, green: 0.23, blue: 0.23, alpha: 1.0)",
                "let d = NSColor(white: 0.5, alpha: 0.2)",
                'case pistachio = "B6D07C"',
            ]
        )
        self.assertEqual(checks(text), {"literal": 5})

    def test_a_conversion_from_a_variable_is_not_a_literal(self) -> None:
        text = "NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)\nNSColor(hex: shade.hex)"
        self.assertEqual(checks(text), {})

    def test_comments_paint_nothing(self) -> None:
        text = '// NSColor(hex: 0xB6D07C)\n/* .systemGreen\n Color.red */\nlet url = "https://x//y"'
        self.assertEqual(checks(text), {})


class Hues(unittest.TestCase):
    def test_named_hues_count(self) -> None:
        text = "\n".join(
            [
                "let a = NSColor.systemGreen",
                "Text(x).foregroundStyle(.orange)",
                "let b = Color.purple",
                "let c = Color(nsColor: .systemTeal)",
            ]
        )
        self.assertEqual(checks(text), {"hue": 4})

    def test_semantic_and_neutral_colours_are_not_hues(self) -> None:
        text = "Color.primary\nColor.secondary\n.foregroundStyle(.tint)\nColor.clear\nNSColor.labelColor"
        self.assertEqual(checks(text), {})


class Retired(unittest.TestCase):
    def test_retired_tokens_are_refused(self) -> None:
        text = "\n".join(
            [
                "let a = CSColor.oliveStatus",
                "let b = CSPalette.brandAccent",
                "static let eyebrowOlive = NSColor.systemGreen",
                "let c = palette.lexicon",
            ]
        )
        self.assertEqual(checks(text), {"retired": 4, "hue": 1})

    def test_a_domain_word_is_not_a_token(self) -> None:
        self.assertEqual(checks("let lexicon = LiveLexicon()\nself.ink = draw"), {})


class RustTuples(unittest.TestCase):
    def test_rgba_tuples_count_and_integers_do_not(self) -> None:
        text = "\n".join(
            [
                "Recording => (1.0, 59.0 / 255.0, 48.0 / 255.0, 0.8),",
                "Agent => (0.6, 0.2, 0.9, 0.85),",
                "let zero = (0, 0, 0, 0);",
                "let caret = to_appkit(100.0, 200.0, 20.0, 1080.0);",
            ]
        )
        self.assertEqual(checks(text, rust=True), {"literal": 2})

    def test_cfg_test_modules_are_skipped(self) -> None:
        text = "\n".join(
            [
                "fn color() -> (f64, f64, f64, f64) { (0.6, 0.2, 0.9, 0.85) }",
                "#[cfg(test)]",
                "mod tests {",
                "    fn t() { assert_eq!(color(), (0.6, 0.2, 0.9, 0.85)); }",
                "}",
                "fn after() -> (f64, f64, f64, f64) { (0.1, 0.2, 0.3, 1.0) }",
            ]
        )
        self.assertEqual(checks(text, rust=True), {"literal": 2})

    def test_rust_names_no_hues(self) -> None:
        self.assertEqual(checks("let c = Color.red;", rust=True), {})

    def test_test_files_are_not_sources(self) -> None:
        self.assertTrue(gate.is_test_source("core/pipeline/streaming/channel_decoder_coverage_tests.rs"))
        self.assertTrue(gate.is_test_source("core/tests/live_lexicon_contracts.rs"))
        self.assertFalse(gate.is_test_source("app/os/hold_badge.rs"))


if __name__ == "__main__":
    unittest.main()
