# SPDX-License-Identifier: Apache-2.0
"""The Python, Java, and Swift fingerprint code must agree on the files in shared/testdata."""

import csv
import struct
import sys
from pathlib import Path

import numpy as np
import pytest
from scipy.signal import resample_poly

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "shared"))

import fingerprint_lab  # noqa: E402

DATA = ROOT / "shared" / "testdata"

with (DATA / "matches.csv").open(encoding="utf-8") as f:
    CASES = list(csv.DictReader(f))


def _reference() -> fingerprint_lab.Fingerprint:
    data = (DATA / "film.csref").read_bytes()
    _, _, duration, count = struct.unpack_from("<4sIdI", data)
    records = np.frombuffer(data, dtype=[("hash", "<u4"), ("frame", "<i4")], count=count, offset=20)
    return fingerprint_lab.Fingerprint(records["frame"], records["hash"], duration)


@pytest.mark.parametrize("case", CASES, ids=[c["excerpt"] for c in CASES])
def test_landmarks_and_match(case):
    pcm = np.fromfile(DATA / f"{case['excerpt']}.s16", dtype="<i2").astype(np.float32) / 32768
    if case["sample_rate"] == "44100":
        pcm = resample_poly(pcm, 1, 4).astype(np.float32)
    times, hashes = fingerprint_lab._peak_pairs(pcm)
    expected = np.loadtxt(
        DATA / f"{case['excerpt']}.landmarks.csv", delimiter=",", skiprows=1, dtype=np.int64
    )
    np.testing.assert_array_equal(np.column_stack([times, hashes]), expected)

    query = fingerprint_lab.Fingerprint(times, hashes, len(pcm) / 11025)
    result = fingerprint_lab.match(_reference(), query)
    assert result["matched"] == (case["matched"] == "true")
    assert result["best_votes"] == int(case["best_votes"])
    if result["matched"]:
        # Neighbouring positions can tie, and the matchers don't break ties the same way.
        found = result["reference_time_at_query_start_seconds"]
        assert found == pytest.approx(float(case["start_seconds"]), abs=0.1)
