"""Fast checks for the Open Images -> YOLO conversion (no network, no images)."""

from __future__ import annotations

import random

import pytest

from fetch_dataset import SubsetIndex, negatives_for, oi_box_to_yolo, select_images, yolo_label_line


def test_corners_become_center_and_size() -> None:
    assert oi_box_to_yolo(0.1, 0.5, 0.2, 0.6) == pytest.approx((0.3, 0.4, 0.4, 0.4))


def test_swapped_corners_are_sorted() -> None:
    assert oi_box_to_yolo(0.5, 0.1, 0.6, 0.2) == pytest.approx((0.3, 0.4, 0.4, 0.4))


def test_boxes_are_clipped_to_the_image() -> None:
    cx, cy, w, h = oi_box_to_yolo(-0.2, 0.4, 0.9, 1.3)  # type: ignore[misc]
    assert (cx, cy, w, h) == pytest.approx((0.2, 0.95, 0.4, 0.1))


def test_degenerate_boxes_are_dropped() -> None:
    assert oi_box_to_yolo(0.3, 0.3, 0.1, 0.5) is None
    assert oi_box_to_yolo(0.1, 0.5, 1.2, 1.4) is None  # entirely below the image


def test_label_line_format() -> None:
    assert yolo_label_line(0, (0.3, 0.4, 0.4, 0.4)) == "0 0.300000 0.400000 0.400000 0.400000"


def test_negative_share_is_twenty_percent() -> None:
    assert negatives_for(800) == 200  # 200 / (800 + 200) = 20 %
    assert negatives_for(0) == 0


def test_selection_rules() -> None:
    idx = SubsetIndex()
    idx.upright = {"door", "group", "plain", "door-label-only", "plain2"}  # "rotated-door" needs rotation
    idx.door_boxes["door"].append((0.5, 0.5, 0.2, 0.6))
    idx.door_boxes["rotated-door"].append((0.5, 0.5, 0.2, 0.6))  # not upright -> skipped
    idx.excluded = {"group"}
    idx.boxed_images = {"door", "group", "rotated-door", "plain", "door-label-only", "plain2"}
    idx.door_label_images = {"door-label-only"}  # tagged "Door" but no box: never a negative

    positives, negatives = select_images(idx, None, random.Random(0))
    assert positives == ["door"]
    assert set(negatives) <= {"plain", "plain2"}
    assert len(negatives) == negatives_for(1)
