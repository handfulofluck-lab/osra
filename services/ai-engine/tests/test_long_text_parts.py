"""A long text is read in parts, line by line, and one dangerous part is enough."""

import math

import pytest

from own_model_service import (
    BATCH_PIECES,
    LABELS,
    MAX_PIECES,
    PART_OVERLAP,
    PART_PIECES,
    AdapterUnavailable,
    LoadedModel,
    part_size,
    score_in_parts,
    split_parts,
)

ROOM = 126
SIZE = 40
SAFE = [0.01] * len(LABELS)


def batches(danger_piece, score=0.9, seen=None):
    """A stand-in model: the third category is high in every part that holds `danger_piece`."""

    def run(parts):
        if seen is not None:
            seen.append(parts)
        return [[*SAFE[:2], score if danger_piece in part else 0.01, *SAFE[3:]] for part in parts]

    return run


def one_line(length):
    pieces = list(range(length))
    return split_parts(pieces, [pieces], ROOM, SIZE)


def screen(*lengths):
    """Lines of these lengths, numbered through, and the whole text."""
    whole = list(range(sum(lengths)))
    ends = [sum(lengths[: i + 1]) for i in range(len(lengths))]
    return whole, [whole[end - length:end] for end, length in zip(ends, lengths)]


@pytest.mark.parametrize("length", [1, SIZE, SIZE + 1, ROOM - 1, ROOM])
def test_one_line_that_fits_is_one_unchanged_part(length):
    # Mutant: splitting a message that fits would change results that are already approved.
    assert one_line(length) == [list(range(length))]


@pytest.mark.parametrize("lengths", [(5, 9), (1,) * SIZE, (20, 0, 20)])
def test_a_few_short_lines_stay_together(lengths):
    # Mutants: read every line alone and lose what they mean together, or read the same part twice.
    whole, lines = screen(*lengths)
    assert split_parts(whole, lines, ROOM, SIZE) == [whole]


@pytest.mark.parametrize("lengths", [(30, 30), (10,) * 12, (12,) * 40, (300, 5), (5, 300), (60, 3, 60, 3)])
def test_the_start_is_read_as_before_and_every_line_again(lengths):
    # Mutants: drop the whole start (a danger spread over several lines), drop a line, or cut through a line that fits.
    whole, lines = screen(*lengths)
    parts = split_parts(whole, lines, ROOM, SIZE)
    assert parts[0] == whole[:ROOM]
    assert {piece for part in parts for piece in part} == set(whole)
    for line in lines:
        if len(line) <= ROOM:
            assert any(set(line) <= set(part) for part in parts[1:])
    assert all(len(part) <= max(SIZE, *(min(len(line), ROOM) for line in lines)) for part in parts[1:])


def test_a_short_line_never_shares_a_part_with_much_harmless_text():
    # Mutant: ignore the size and fill the parts up to the model's limit.
    whole, lines = screen(*(12,) * 40)
    assert max(map(len, split_parts(whole, lines, ROOM, SIZE)[1:])) <= SIZE < ROOM


def test_the_newest_line_comes_right_after_the_start():
    # Mutant: read from the top, so that on a slow machine the newest message is the one left out.
    whole, lines = screen(*(30,) * 20)
    parts = split_parts(whole, lines, ROOM, SIZE)
    assert parts[1] == lines[-1]
    assert parts[1:] == sorted(parts[1:], reverse=True)


@pytest.mark.parametrize("length", [ROOM + 1, 220, 221, 400, 1_000, 1_500])
def test_one_very_long_line_has_overlapping_parts_and_no_gap(length):
    # Mutants: drop the tail, leave a gap, or end with a few pieces without context.
    parts = one_line(length)
    assert parts[0] == list(range(ROOM))
    assert parts[1] == list(range(length - ROOM, length))
    assert {piece for part in parts for piece in part} == set(range(length))
    in_text_order = sorted(parts)
    for before, after in zip(in_text_order, in_text_order[1:]):
        assert len(set(before) & set(after)) >= PART_OVERLAP


@pytest.mark.parametrize("danger", [0, 125, 126, 500, 999])
def test_danger_anywhere_in_a_long_text_is_found(danger):
    # Mutants: score the first part only, or average the parts so that harmless text hides one bad line.
    for lengths in ((1_000,), (10,) * 100):
        parts = split_parts(*screen(*lengths), ROOM, SIZE)
        scores = score_in_parts(parts, batches(danger))
        assert scores[LABELS[2]] == 0.9
        assert all(scores[label] == 0.01 for label in LABELS if label != LABELS[2])
        assert scores.parts_read == scores.parts_total == len(parts)


def test_every_part_is_scored_once_in_order_and_batches_stay_small():
    # Mutant: one batch with everything in it, which no time limit can stop.
    seen = []
    parts = split_parts(*screen(*(10,) * 90, 200, 7), ROOM, SIZE)
    score_in_parts(parts, batches(-1, seen=seen))
    assert [part for batch in seen for part in batch] == parts
    assert all(max(map(len, batch)) * len(batch) <= BATCH_PIECES for batch in seen)


def test_an_endless_text_is_read_up_to_the_limit_and_says_so():
    # Mutant: no upper limit, so one text keeps the engine busy for everybody else.
    seen = []
    parts = split_parts(*screen(*(10,) * 900), ROOM, SIZE)
    scores = score_in_parts(parts, batches(-1, seen=seen))
    read = sum(len(part) for batch in seen for part in batch)
    assert MAX_PIECES - BATCH_PIECES < read <= MAX_PIECES
    assert scores.parts_read == sum(map(len, seen)) < scores.parts_total == len(parts)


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
        one_line(1_000), batches(-1), budget_seconds=4.0, clock=slow_clock(seconds_per_batch)
    )
    assert (scores.parts_read, scores.parts_total) == (read, 11)


def test_a_stopped_text_has_its_start_and_its_end_read():
    for lengths in ((1_000,), (10,) * 100):
        for danger in (0, 999):
            parts = split_parts(*screen(*lengths), ROOM, SIZE)
            scores = score_in_parts(parts, batches(danger), budget_seconds=4.0, clock=slow_clock(9.0))
            assert scores[LABELS[2]] == 0.9


@pytest.mark.parametrize("room", [16, 126, 128, 129, 254, 510])
@pytest.mark.parametrize("lengths", [(1_150,), (575, 575), (10,) * 115])
def test_the_first_batch_has_the_start_and_the_newest_end_for_every_model_length(room, lengths):
    # Mutant: the batch size alone decides, so from 129 pieces a slow machine reads the start only.
    parts = split_parts(*screen(*lengths), room, room)
    for danger in (0, 1_149):
        seen = []
        scores = score_in_parts(parts, batches(danger, seen=seen), budget_seconds=4.0, clock=slow_clock(2.1))
        assert scores[LABELS[2]] == 0.9
        assert scores.parts_read == sum(map(len, seen)) < scores.parts_total
        assert seen[0][:2] == parts[:2]


@pytest.mark.parametrize("bad", [math.nan, math.inf, -0.1, 1.1])
def test_one_broken_part_fails_the_whole_text(bad):
    # Mutant: max() over the parts would hide a NaN and report the text as checked.
    with pytest.raises(AdapterUnavailable):
        score_in_parts(one_line(1_000), batches(500, score=bad))


@pytest.mark.parametrize("rows", [lambda parts: [SAFE] * (len(parts) - 1), lambda parts: [SAFE[:-1]] * len(parts)])
def test_a_missing_part_or_category_fails_the_whole_text(rows):
    with pytest.raises(AdapterUnavailable):
        score_in_parts(one_line(1_000), rows)


def test_each_language_has_its_own_part_size_and_the_model_limit_wins():
    # Mutants: one size for all, or a part longer than the model can read.
    assert {lang: part_size(lang, ROOM) for lang in PART_PIECES} == dict(PART_PIECES)
    assert part_size("fr", ROOM) == part_size("tr", ROOM) == part_size("ur", ROOM) == part_size(None, ROOM) == ROOM
    assert all(part_size(lang, 20) == 20 for lang in (*PART_PIECES, "fr", None))
    assert all(PART_OVERLAP < size <= ROOM for size in PART_PIECES.values())


def test_the_language_reaches_the_scorer_and_a_plain_scorer_still_works():
    # Mutant: score with the default size, because one model serves several languages.
    seen = []
    model = LoadedModel("v", "m", "0" * 64, lambda text: "plain", lambda text, lang: seen.append((text, lang)) or "own")
    assert model.score("hi", "ms") == "own"
    assert seen == [("hi", "ms")]
    assert LoadedModel("v", "m", "0" * 64, lambda text: "plain").score("hi", "ms") == "plain"
