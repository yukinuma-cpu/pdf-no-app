import unittest

from score import bag_metrics, cer, exact_matches, normalized


class ExactMatchesTest(unittest.TestCase):
    def test_cell_separators_order_and_inline_space(self):
        expected = "品名\t数\n架空　見本\t２"
        for actual in ("品名\t数\n架空 見本\t2", "品名\n架空見本\n数\n2"):
            with self.subTest(actual=actual):
                self.assertEqual(exact_matches("table", expected, actual, {}), (4, 4))

    def test_cell_merge_and_extra_duplicate(self):
        self.assertEqual(exact_matches("table", "甲\t乙", "甲 乙", {}), (0, 2))
        self.assertEqual(exact_matches("form", "甲\t乙", "甲\n乙\n甲", {}), (2, 3))

    def test_yen_formats_and_duplicate_counts(self):
        expected = "¥1,280\n¥216\n¥216"
        self.assertEqual(exact_matches("receipt", expected, "￥ １，２８０\n216円\n¥1280", {}), (2, 3))

    def test_non_yen_and_malformed_amounts(self):
        actual = "2026/12/11\n8%\nY216\n¥216.00\n¥216,20"
        self.assertEqual(exact_matches("receipt", "¥216", actual, {}), (0, 1))


class BagMetricsTest(unittest.TestCase):
    def test_reordered_lines(self):
        expected, actual = "商品 甲\n金額 120", "金額\t120\r\n商品甲"
        normalized_cer = cer(normalized(expected), normalized(actual))
        metrics = bag_metrics(expected, actual, normalized_cer)

        self.assertGreater(normalized_cer, 0)
        self.assertEqual(metrics, {
            "bag_recall": 1.0,
            "bag_precision": 1.0,
            "bag_f1": 1.0,
            "order_gap": normalized_cer,
        })

    def test_repeated_characters_and_clipping(self):
        expected, actual = "ＡＡＡ", "AA"
        metrics = bag_metrics(expected, actual, cer(normalized(expected), normalized(actual)))
        self.assertEqual(metrics["order_gap"], 0.0)

        metrics = bag_metrics("ああい", "あいいい", 0.0)
        self.assertAlmostEqual(metrics["bag_recall"], 2 / 3)
        self.assertEqual(metrics["bag_precision"], 0.5)
        self.assertAlmostEqual(metrics["bag_f1"], 4 / 7)

    def test_empty_inputs(self):
        self.assertEqual(bag_metrics(" \n", "\t", 0.0)["bag_f1"], 1.0)
        self.assertEqual(bag_metrics("あ", "", 1.0)["bag_f1"], 0.0)
        self.assertEqual(bag_metrics("", "あ", 1.0)["bag_f1"], 0.0)
