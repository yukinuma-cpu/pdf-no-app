#!/usr/bin/env bash
set -euo pipefail

variant=${1:?Specify mobile or server}
destination=${2:?Specify model directory}
mkdir -p "$destination"

download() {
  local repo=$1 revision=$2 source=$3 target=$4 digest=$5
  local path="$destination/$target"
  curl --fail --silent --show-error --location --retry 3 --max-time 180 \
    --proto '=https' --proto-redir '=https' \
    "https://huggingface.co/PaddlePaddle/${repo}_onnx/resolve/$revision/$source" \
    --output "$path.part"
  printf '%s  %s\n' "$digest" "$path.part" | sha256sum --check
  mv "$path.part" "$path"
}

case "$variant" in
  mobile)
    download PP-OCRv5_mobile_det e6f4fa85f00e168c862bc462aebca69eef9b3d3d inference.onnx det.onnx a431985659dc921974177a95adcfbb90fd9e51989a5e04d70d0b75f597b6e61d
    download PP-OCRv5_mobile_rec ed152b8b495f84de93cda5709d768548a9127622 inference.onnx rec.onnx da72dc72ca4dc220df0dfde68c1dedc31c58d3e76a25871122e5056227d50092
    download PP-OCRv5_mobile_rec ed152b8b495f84de93cda5709d768548a9127622 inference.yml rec.yml 5dfeb2777f6d0db8177d8128a8acfcf6e6276dc4ac73ea3bf0dc06d6a5e85d8e
    ;;
  server)
    download PP-OCRv5_server_det dcf248c4dcc064c6d030db241255f9e8fbc6733a inference.onnx det.onnx 10803475a591f7dc623e24670fb5752ec94d39a1f8cf069aac1b6f0ce19cfc85
    download PP-OCRv5_server_rec b70df217f4fd99d14f970bad092cebe7d74cc4d1 inference.onnx rec.onnx d9dc333c9c7b042c6dffb8e33d72b6f65c9c1d463d0a3c2f78174fea55e94752
    download PP-OCRv5_server_rec b70df217f4fd99d14f970bad092cebe7d74cc4d1 inference.yml rec.yml 2c719dba044c4e2228aef8ff92f5f575394d75d24c16de096a33b7cfd902f66d
    ;;
  *)
    echo "Unknown model variant: $variant" >&2
    exit 2
    ;;
esac
download PP-LCNet_x1_0_textline_ori 7fdcf3cf7061163eda7183b224aa334bd33068f7 inference.onnx ori.onnx 38aa97cd4be591e0ad304e659f07ba30d946f27a63315433f6659c69c8778345

python - "$destination" <<'PY'
import json
from pathlib import Path
import sys

import yaml

root = Path(sys.argv[1])
config = yaml.safe_load((root / "rec.yml").read_text(encoding="utf-8"))
postprocess = config["PostProcess"]
assert postprocess["name"] == "CTCLabelDecode"
dictionary = postprocess["character_dict"]
assert dictionary and all(isinstance(char, str) for char in dictionary)
(root / "dictionary.json").write_text(json.dumps(dictionary, ensure_ascii=False), encoding="utf-8")
PY
