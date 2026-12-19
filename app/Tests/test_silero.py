import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Sources/S2TCore/Resources"))
from silero import segments


class PauseTests(unittest.TestCase):
    def split(self, sequence, pause=500):
        return list(segments(((bytes([x]), x / 100) for x in sequence), pause))

    def test_silence_and_clicks(self):
        self.assertEqual(self.split([0] * 500 + [90] * 2 + [0] * 500), [])

    def test_pause_boundary_and_flush(self):
        phrase = [90] * 4
        self.assertEqual(len(self.split(phrase + [0] * 15 + phrase)), 1)
        self.assertEqual(len(self.split(phrase + [0] * 16 + phrase)), 2)
        self.assertEqual(len(self.split(phrase + [0] * 16 + phrase, 800)), 1)
        self.assertEqual(self.split(phrase), [bytes(phrase)])

    def test_no_replayed_frames(self):
        result = self.split([0] * 40 + [90] * 4 + [0] * 40 + [80] * 6)
        self.assertEqual(result, [bytes(8) + bytes([90] * 4) + bytes(6), bytes(8) + bytes([80] * 6)])

    def test_continuous_speech(self):
        audio = [90] * 2000
        result = self.split(audio)
        self.assertEqual(len(result), 3)
        self.assertEqual(b"".join(result), bytes(audio))


if __name__ == "__main__":
    unittest.main()
