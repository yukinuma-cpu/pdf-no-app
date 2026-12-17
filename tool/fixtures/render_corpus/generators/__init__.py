"""Synthetic PDF generators for the render-correctness regression corpus."""

from __future__ import annotations


def pdf_rect_to_norm_bbox(
    x0: float,
    y0: float,
    x1: float,
    y1: float,
    page_width: float,
    page_height: float,
) -> list[float]:
    """Convert bottom-left PDF point bounds to top-left normalized [x0, y0, x1, y1]."""
    nx0 = max(0.0, min(1.0, x0 / page_width))
    ny0 = max(0.0, min(1.0, (page_height - y1) / page_height))
    nx1 = max(0.0, min(1.0, x1 / page_width))
    ny1 = max(0.0, min(1.0, (page_height - y0) / page_height))
    return [round(nx0, 5), round(ny0, 5), round(nx1, 5), round(ny1, 5)]


def topleft_rect_to_norm_bbox(
    x0: float,
    y0: float,
    x1: float,
    y1: float,
    page_width: float,
    page_height: float,
) -> list[float]:
    """Convert top-left point bounds (e.g. Cairo) to top-left normalized [x0, y0, x1, y1]."""
    nx0 = max(0.0, min(1.0, x0 / page_width))
    ny0 = max(0.0, min(1.0, y0 / page_height))
    nx1 = max(0.0, min(1.0, x1 / page_width))
    ny1 = max(0.0, min(1.0, y1 / page_height))
    return [round(nx0, 5), round(ny0, 5), round(nx1, 5), round(ny1, 5)]
