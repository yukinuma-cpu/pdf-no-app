import unittest

from score import bag_metrics, cer, normalized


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
