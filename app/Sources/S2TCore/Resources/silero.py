"""Read mono 16 kHz float PCM, emit length-prefixed speech segments."""
import struct
import sys
from collections import deque

FRAME = 512
BYTES = FRAME * 4


def segments(frames, pause_ms):
    # 32 ms frames. Keep the recurrent state across pauses in the caller.
    before = deque(maxlen=8)
    active = []
    voiced = quiet = 0
    for frame, probability in frames:
        speech = probability >= (0.35 if active else 0.5)
        if not active:
            if not speech:
                before.append(frame)
                continue
            active.extend(before)
            before.clear()
        active.append(frame)
        if speech:
            voiced += 1
            quiet = 0
        else:
            quiet += 1
        if quiet * 32 >= pause_ms or len(active) * 32 >= 30000:
            if voiced >= 3:
                # Retain about 200 ms after speech, never replay frames.
                yield b"".join(active[:len(active) - max(0, quiet - 6)])
            active = []
            voiced = quiet = 0
    if voiced >= 3:
        yield b"".join(active)


def scores(source, path):
    import numpy as np
    import onnxruntime as ort

    ort.disable_telemetry_events()
    opts = ort.SessionOptions()
    opts.intra_op_num_threads = 1
    opts.inter_op_num_threads = 1
    session = ort.InferenceSession(path, opts, providers=["CPUExecutionProvider"])
    state = np.zeros((2, 1, 128), dtype=np.float32)
    rate = np.array(16000, dtype=np.int64)
    context = np.zeros(64, dtype=np.float32)
    while frame := source.read(BYTES):
        samples = np.frombuffer(frame.ljust(BYTES, b"\0"), dtype="<f4")
        window = np.concatenate((context, samples))[None, :]
        output, state = session.run(None, {"input": window, "state": state, "sr": rate})
        context = samples[-64:]
        yield frame, output.item()


if __name__ == "__main__":
    for pcm in segments(scores(sys.stdin.buffer, sys.argv[1]), int(sys.argv[2])):
        sys.stdout.buffer.write(struct.pack("<I", len(pcm)) + pcm)
        sys.stdout.buffer.flush()
