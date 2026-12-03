#!/bin/sh
# Đóng gói bản cài: SmartLab_platform_v<phiên bản>.zip (thư mục bên trong vẫn là SmartLab_platform/)
# Dùng: sh make_release.sh <thư mục đích>
set -e
cd "$(dirname "$0")"
VER=$(sed -n 's/^__version__ = "\(.*\)"/\1/p' smartlab/__init__.py)
OUT="${1:-.}/SmartLab_platform_v${VER}.zip"
git archive --format=zip --prefix=SmartLab_platform/ -o "$OUT" HEAD:smartlab/platform 2>/dev/null \
  || (cd ../.. && git archive --format=zip --prefix=SmartLab_platform/ -o "$OUT" HEAD:smartlab/platform)
echo "$OUT"
