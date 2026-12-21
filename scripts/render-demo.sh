#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
out="${1:-$repo_root/demo.mp4}"

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

clang -fobjc-arc -O2 -Wall -Wextra \
  -framework Cocoa -framework QuartzCore -framework AudioToolbox \
  "$repo_root/src/hud.m" "$repo_root/scripts/render-demo.m" -o "$tmpdir/render-demo"

if [[ "$out" == --social ]]; then
  exec "$tmpdir/render-demo" --social "$repo_root/assets/social-preview.png"
fi

"$tmpdir/render-demo" "$tmpdir/demo.bgra"

if [[ "$out" == *.webp ]]; then
  ffmpeg_args=(
    -y -f rawvideo -pix_fmt bgra -s 1280x304 -r 60 -i "$tmpdir/demo.bgra"
    -c:v libwebp_anim -loop 0 -lossless 0 -quality 85 -compression_level 6 "$out"
  )
else
  python3 - "$repo_root/sounds" "$tmpdir/demo-audio.wav" <<'EOF'
import struct, sys, wave

sounds_dir, out_wav = sys.argv[1], sys.argv[2]
sr = 48000
n = int(sr * 6.9)
out = [0.0] * n

def load_wav(path):
    with wave.open(path, "rb") as wf:
        frames = wf.readframes(wf.getnframes())
        return [s / 32767.0 for s in struct.unpack("<" + "h" * (len(frames) // 2), frames)]

for t_s, name in [
    (0.45, "prompt.wav"),
    (2.65, "confirm.wav"),
    (3.90, "prompt.wav"),
    (5.60, "timeout.wav"),
]:
    off = int(sr * t_s)
    for i, v in enumerate(load_wav(f"{sounds_dir}/{name}")):
        if 0 <= off + i < n:
            out[off + i] += v

with wave.open(out_wav, "wb") as wf:
    wf.setnchannels(1)
    wf.setsampwidth(2)
    wf.setframerate(sr)
    wf.writeframes(struct.pack("<" + "h" * n, *[int(max(-0.98, min(0.98, s)) * 32767) for s in out]))
EOF

  ffmpeg_args=(
    -y -f rawvideo -pix_fmt bgra -s 1280x304 -r 60 -i "$tmpdir/demo.bgra"
    -i "$tmpdir/demo-audio.wav"
    -c:v libx264 -pix_fmt yuv420p -crf 14 -preset slow -movflags +faststart
    -c:a aac -b:a 192k "$out"
  )
fi

if command -v ffmpeg >/dev/null 2>&1; then
  ffmpeg "${ffmpeg_args[@]}" 2>/dev/null
elif command -v nix >/dev/null 2>&1; then
  nix shell nixpkgs#ffmpeg -c ffmpeg "${ffmpeg_args[@]}" 2>/dev/null
else
  echo "render-demo.sh: ffmpeg is required (install ffmpeg or nix)" >&2
  exit 1
fi

echo "Wrote $out"
