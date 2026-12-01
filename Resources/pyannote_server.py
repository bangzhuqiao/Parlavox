#!/usr/bin/env python3
"""
pyannote.audio diarization service — stdin/stdout JSON protocol.

Input  (from Swift): {"action": "diarize", "audio_path": "/path/to/audio.wav", "num_speakers": 3}
                   | {"action": "ping"}
Output (to  Swift):  {"speakers": [{"label": "SPEAKER_00", "start": 0.5, "end": 2.3}, ...], "audio_path": "..."}
                   | {"status": "ready"|"starting"|"error", "message": "..."}
                   | {"pong": true, "pipeline_ready": true}
"""
import sys
import json
import os


def load_pipeline():
    try:
        from pyannote.audio import Pipeline
        import torch

        hf_token = os.environ.get("HF_TOKEN", "")
        if hf_token:
            pipeline = Pipeline.from_pretrained(
                "pyannote/speaker-diarization-community-1",
                use_auth_token=hf_token,
            )
        else:
            pipeline = Pipeline.from_pretrained(
                "pyannote/speaker-diarization-3.1",
                use_auth_token=hf_token or None,
            )

        if torch.backends.mps.is_available():
            pipeline.to(torch.device("mps"))

        return pipeline, None
    except Exception as e:
        return None, str(e)


def diarize(pipeline, audio_path: str, num_speakers=None) -> list:
    try:
        kwargs = {}
        if num_speakers:
            kwargs["num_speakers"] = int(num_speakers)
        diarization = pipeline(audio_path, **kwargs)
        result = []
        for turn, _, speaker in diarization.itertracks(yield_label=True):
            result.append({"label": speaker,
                           "start": round(turn.start, 3),
                           "end":   round(turn.end, 3)})
        return result
    except Exception as e:
        return []


def emit(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()


def main():
    emit({"status": "starting"})
    pipeline, error = load_pipeline()
    if error:
        emit({"status": "error", "message": error})
    else:
        emit({"status": "ready"})

    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            msg = json.loads(line)
        except json.JSONDecodeError:
            continue

        action = msg.get("action")
        if action == "diarize":
            if pipeline:
                speakers = diarize(pipeline, msg["audio_path"],
                                   msg.get("num_speakers"))
            else:
                speakers = []
            emit({"speakers": speakers, "audio_path": msg.get("audio_path", "")})
        elif action == "ping":
            emit({"pong": True, "pipeline_ready": pipeline is not None})


if __name__ == "__main__":
    main()
