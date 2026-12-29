#!/usr/bin/env bash
# Draws the five OSRA Parent pictures for the Google listing, English and Arabic, and puts them in
# docs/store/play/images/. Run it on the commit of the build that goes to Google: a listing picture must show
# that build. Uses a made-up family; needs no server and no phone. Needs Python with Pillow, because Google
# takes no picture with transparency.
set -euo pipefail
cd "$(dirname "$0")/.."
export OSRA_SCREENS_DIR="$PWD/build/store-listing"
rm -rf "${OSRA_SCREENS_DIR:?}"

# The middle of the morning, as in screen_pictures.sh.
hour=$((10#$(date -u +%H)))
export TZ="DAY$((hour - 10))"

# Same switches as the store build in .github/workflows/parent-app.yml.
flutter test --no-pub --dart-define=OSRA_UX_FINAL=true --dart-define=API_BASE=https://api.example.com \
  test/screens/store_listing.dart

python3 - "$OSRA_SCREENS_DIR" ../../docs/store/play/images <<'PY'
import glob, os, sys, tempfile
from PIL import Image
source, target = sys.argv[1:]
pictures = {}
for path in sorted(glob.glob(f'{source}/*/*.light.store.png')):
    slot = path.split(os.sep)[-2], os.path.basename(path).split('-')[0]
    pictures.setdefault(slot, []).append(path)

# Checked before anything is replaced: with one picture missing, last time's would stay in the listing unseen.
wanted = {(language, str(number)) for language in ('en', 'ar') for number in range(1, 6)}
wrong = []
for slot in sorted(wanted | pictures.keys()):
    drawn, needed = len(pictures.get(slot, [])), int(slot in wanted)
    if drawn != needed:
        wrong.append(f'{"-".join(slot)}: {drawn} drawn, {needed} wanted')
if wrong:
    sys.exit('No picture replaced. ' + '; '.join(wrong))

# All ten are read and written next to their target first, so a broken picture stops the script before the first one
# is replaced.
with tempfile.TemporaryDirectory(dir=target) as ready:
    names = []
    for (language, number), (path,) in sorted(pictures.items()):
        names.append(f'parent-screenshot-{language}-{number}.png')
        Image.open(path).convert('RGB').save(f'{ready}/{names[-1]}')
    for name in names:
        os.replace(f'{ready}/{name}', f'{target}/{name}')
        print(f'{target}/{name}')
PY
