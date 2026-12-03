#!/bin/sh
# Đóng gói bản cài: SmartLab_platform_v<phiên bản>.zip (thư mục bên trong vẫn là SmartLab_platform/)
# Dùng: sh make_release.sh <thư mục đích>   (đóng gói bản đã commit – HEAD)
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
VER=$(sed -n 's/^__version__ = "\(.*\)"/\1/p' "$HERE/smartlab/__init__.py")
DEST=$(cd "${1:-.}" && pwd)
OUT="$DEST/SmartLab_platform_v${VER}.zip"
cd "$(git -C "$HERE" rev-parse --show-toplevel)"
git archive --format=zip --prefix=SmartLab_platform/ -o "$OUT" HEAD:smartlab/platform
echo "$OUT"
