# /// script
# requires-python = "==3.12.*"
# dependencies = ["torch", "librosa", "numpy", "pyyaml", "yt-dlp[default]"]
# ///
"""Find a song on YouTube and recognize its chords with the pretrained BTC model (github.com/jayg996/BTC-ISMIR19).

Usage: analyze.py ARTIST TITLE DURATION_SECONDS WORK_DIR
Prints {"video": url, "segments": [[start, end, chord, simple_chord], ...]} or {"error": message} as JSON.
"""
import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

BTC = Path(__file__).parent / 'btc'

ROOTS = ['C', 'C#', 'D', 'Eb', 'E', 'F', 'F#', 'G', 'Ab', 'A', 'Bb', 'B']
QUALITIES = ['m', '', 'dim', 'aug', 'm6', '6', 'm7', 'm(maj7)', 'maj7', '7', 'dim7', 'm7b5', 'sus2', 'sus4']
MINOR = {'m', 'dim', 'm6', 'm7', 'm(maj7)', 'dim7', 'm7b5'}


def yt_dlp(*args):
    cmd = [sys.executable, '-m', 'yt_dlp', '--quiet', '--no-warnings', '--js-runtimes', 'node', *args]
    return subprocess.run(cmd, check=True, capture_output=True, text=True).stdout


def normalize(s):
    return re.sub(r'[^a-z0-9]', '', s.lower())


def find_video(artist, title, duration):
    """The first search hit with the same length as the Spotify track, preferring the artist's own channels."""
    found = json.loads(yt_dlp('--flat-playlist', '-J', f'ytsearch10:{artist} {title}'))
    candidates = [e for e in found.get('entries', []) if e.get('duration') and abs(e['duration'] - duration) <= 3]
    own = [e for e in candidates if normalize(e.get('channel') or '').removesuffix('topic') == normalize(artist)]
    best = (own or candidates or [None])[0]
    return best and f"https://www.youtube.com/watch?v={best['id']}"


def recognize(audio_path):
    sys.path.insert(0, str(BTC))
    import numpy as np
    np.float = float  # removed alias the BTC code still uses
    import librosa
    import torch
    import yaml
    from btc_model import BTC_model
    from utils.hparams import HParams

    config = HParams(**yaml.safe_load((BTC / 'run_config.yaml').read_text()))
    config.feature['large_voca'] = True
    config.model['num_chords'] = 170
    checkpoint = torch.load(BTC / 'btc_model_large_voca.pt', map_location='cpu', weights_only=False)
    model = BTC_model(config=config.model)
    model.load_state_dict(checkpoint['model'])
    model.eval()

    # Same features as BTC's audio_file_to_features: log-magnitude CQT, computed in 10 second chunks.
    hz, chunk = config.mp3['song_hz'], int(config.mp3['song_hz'] * config.mp3['inst_len'])
    wav, _ = librosa.load(audio_path, sr=hz, mono=True)
    cqt = lambda w: librosa.cqt(w, sr=hz, n_bins=config.feature['n_bins'], bins_per_octave=config.feature['bins_per_octave'], hop_length=config.feature['hop_length'])
    chunks = [wav[i:i + chunk] for i in range(0, len(wav), chunk)]
    feature = np.log(np.abs(np.concatenate([cqt(c) for c in chunks], axis=1)) + 1e-6)
    time_unit = config.mp3['inst_len'] / config.model['timestep']
    frames = int(len(wav) / hz / time_unit)

    n = config.model['timestep']
    feature = (feature.T - checkpoint['mean']) / checkpoint['std']
    feature = np.pad(feature, ((0, n - feature.shape[0] % n), (0, 0)))
    x = torch.tensor(feature, dtype=torch.float32).unsqueeze(0)
    preds = []
    with torch.no_grad():
        for t in range(x.shape[1] // n):
            out, _ = model.self_attn_layers(x[:, t * n:(t + 1) * n, :])
            p, _ = model.output_layer(out)
            preds += p.squeeze().tolist()

    segments, start = [], 0
    for i in range(1, frames + 1):
        if i == frames or preds[i] != preds[start]:
            if preds[start] < 168:  # 168 = unknown chord, 169 = no chord
                root, quality = ROOTS[preds[start] // 14], QUALITIES[preds[start] % 14]
                segments.append([round(start * time_unit, 2), round(i * time_unit, 2), root + quality, root + ('m' if quality in MINOR else '')])
            start = i
    return segments


def main():
    artist, title, duration, work_dir = sys.argv[1], sys.argv[2], float(sys.argv[3]), Path(sys.argv[4])
    video = find_video(artist, title, duration)
    if not video:
        print(json.dumps({'error': 'no matching video found'}))
        return
    work_dir.mkdir(parents=True, exist_ok=True)
    audio = work_dir / 'audio.mp3'
    try:
        yt_dlp('-x', '--audio-format', 'mp3', '--force-overwrites', '-o', str(work_dir / 'audio.%(ext)s'), video)
        print(json.dumps({'video': video, 'segments': recognize(audio)}))
    finally:
        shutil.rmtree(work_dir, ignore_errors=True)


if __name__ == '__main__':
    main()
