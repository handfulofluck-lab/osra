"""A text longer than one model input is read in overlapping parts, and one dangerous part is enough."""

import math

import pytest

from own_model_service import (
    LABELS,
    MAX_PARTS,
    PART_OVERLAP,
    AdapterUnavailable,
    score_in_parts,
    split_parts,
)

ROOM = 126
SAFE = [0.01] * len(LABELS)


def batches(danger_piece, score=0.9, seen=None):
    """A stand-in model: the third category is high in every part that holds `danger_piece`."""

    def run(parts):
        if seen is not None:
            seen.extend(parts)
        return [[*SAFE[:2], score if danger_piece in part else 0.01, *SAFE[3:]] for part in parts]

    return run


@pytest.mark.parametrize("length", [1, ROOM - 1, ROOM])
def test_a_short_text_is_one_unchanged_part(length):
    # Mutant: splitting a text that fits would change results that are already approved.
    pieces = list(range(length))
    assert split_parts(pieces, ROOM) == ([pieces], 1)


@pytest.mark.parametrize("length", [ROOM + 1, 220, 221, 400, 1_000, 1_500])
def test_every_piece_is_read_and_neighbours_overlap(length):
    # Mutants: drop the tail, leave a gap, or end with a few pieces without context.
    pieces = list(range(length))
    parts, total = split_parts(pieces, ROOM)
    assert len(parts) == total <= MAX_PARTS
    assert parts[0] == pieces[:ROOM]
    assert parts[1] == pieces[-ROOM:]
    assert {piece for part in parts for piece in part} == set(pieces)
    in_text_order = sorted(parts)
    for before, after in zip(in_text_order, in_text_order[1:]):
        assert len(set(before) & set(after)) >= PART_OVERLAP


def test_a_very_long_text_keeps_the_start_and_the_newest_parts():
    # Mutant: keep the oldest parts, although a chat screen shows its newest message last.
    pieces = list(range(5_000))
    parts, total = split_parts(pieces, ROOM)
    assert len(parts) == MAX_PARTS < total
    assert parts[0] == pieces[:ROOM]
    assert parts[1] == pieces[-ROOM:]
    newest = {piece for part in parts[1:] for piece in part}
    assert newest == set(range(min(newest), 5_000))


@pytest.mark.parametrize("danger", [0, 125, 126, 500, 999])
def test_danger_anywhere_in_a_long_text_is_found(danger):
    # Mutants: score the first part only, or average the parts so that harmless text hides one bad line.
    scores = score_in_parts(list(range(1_000)), ROOM, batches(danger))
    assert scores[LABELS[2]] == 0.9
    assert all(scores[label] == 0.01 for label in LABELS if label != LABELS[2])
    assert scores.parts_read == scores.parts_total == 11


def test_every_part_is_scored_once_and_in_order():
    seen = []
    pieces = list(range(1_000))
    score_in_parts(pieces, ROOM, batches(-1, seen=seen))
    assert seen == split_parts(pieces, ROOM)[0]


def slow_clock(seconds_per_batch):
    # score_in_parts asks once at the start and once after every batch.
    return iter(i * seconds_per_batch for i in range(100)).__next__


@pytest.mark.parametrize(
    ("seconds_per_batch", "read"),
    [(0.1, 11), (0.8, 10), (1.0, 8), (2.0, 4), (2.1, 2), (9.0, 2)],
)
def test_reading_stops_in_time_and_says_how_much_was_read(seconds_per_batch, read):
    # Mutants: read on until the caller gives up (no answer at all), or claim that everything was read.
    scores = score_in_parts(
        list(range(1_000)), ROOM, batches(-1), budget_seconds=4.0, clock=slow_clock(seconds_per_batch)
    )
    assert (scores.parts_read, scores.parts_total) == (read, 11)


def test_a_stopped_text_has_its_start_and_its_end_read():
    # Mutant: read from the front, so that on a slow machine the newest message is the one left out.
    for danger in (0, 999):
        scores = score_in_parts(
            list(range(1_000)), ROOM, batches(danger), budget_seconds=4.0, clock=slow_clock(9.0)
        )
        assert scores[LABELS[2]] == 0.9


@pytest.mark.parametrize("bad", [math.nan, math.inf, -0.1, 1.1])
def test_one_broken_part_fails_the_whole_text(bad):
    # Mutant: max() over the parts would hide a NaN and report the text as checked.
    with pytest.raises(AdapterUnavailable):
        score_in_parts(list(range(1_000)), ROOM, batches(500, score=bad))


@pytest.mark.parametrize("rows", [lambda parts: [SAFE] * (len(parts) - 1), lambda parts: [SAFE[:-1]] * len(parts)])
def test_a_missing_part_or_category_fails_the_whole_text(rows):
    with pytest.raises(AdapterUnavailable):
        score_in_parts(list(range(1_000)), ROOM, rows)
