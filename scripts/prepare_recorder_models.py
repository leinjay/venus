"""Stage the pinned offline recording models in the iPhone app resources."""

import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess


ROOT = Path(__file__).resolve().parents[1]
QWEN_REVISION = "1.7b-int8-cb045ad80b8970c9d411d463e5b78991a566596c-c69fb1666ccb59a82c09840c511a6c894e6a2482"
SOURCES = {
    "segmentation.int8.onnx": (
        "https://huggingface.co/csukuangfj/sherpa-onnx-pyannote-segmentation-3-0/resolve/9403a6902bb58e3d5ae8c7e77c3422de279db2e0/model.int8.onnx",
        "d582f4b4c6b48205de7e0643c57df0df5615a3c176189be3fc461e9d18827b5d",
    ),
    "speaker-embedding.zh.onnx": (
        "https://huggingface.co/csukuangfj/speaker-embedding-models/resolve/8be2a75c9ed7a590538b268e46fbb65e1aa9d208/3dspeaker_speech_eres2netv2_sv_zh-cn_16k-common.onnx",
        "bf1a75b9930474cf3389ef415e6e5d38ca96fea4a3a00f7e301d080a58ee2239",
    ),
    "qwen3-asr/conv_frontend.onnx": (
        "https://modelscope.cn/models/zengshuishui/Qwen3-ASR-onnx/resolve/cb045ad80b8970c9d411d463e5b78991a566596c/model_1.7B/conv_frontend.onnx",
        "fa894a4ba53da6a4238f2a6ca0b09362e505d39cecbd646051b033e2e8d7e2fb",
    ),
    "qwen3-asr/encoder.int8.onnx": (
        "https://modelscope.cn/models/zengshuishui/Qwen3-ASR-onnx/resolve/c69fb1666ccb59a82c09840c511a6c894e6a2482/model_1.7B/encoder.int8.onnx",
        "436fbd910a0c8914851e5ac1354e807be9f283d08a5da728adaa609731c41469",
    ),
    "qwen3-asr/decoder.int8.onnx": (
        "https://modelscope.cn/models/zengshuishui/Qwen3-ASR-onnx/resolve/cb045ad80b8970c9d411d463e5b78991a566596c/model_1.7B/decoder.int8.onnx",
        "c43c853fa6e97d08365cb8a5502b360b595cd43c00dc60e4d8ca7cc18cad460b",
    ),
    "qwen3-asr/tokenizer/merges.txt": (
        "https://modelscope.cn/models/zengshuishui/Qwen3-ASR-onnx/resolve/c69fb1666ccb59a82c09840c511a6c894e6a2482/tokenizer/merges.txt",
        "8831e4f1a044471340f7c0a83d7bd71306a5b867e95fd870f74d0c5308a904d5",
    ),
    "qwen3-asr/tokenizer/tokenizer_config.json": (
        "https://modelscope.cn/models/zengshuishui/Qwen3-ASR-onnx/resolve/c69fb1666ccb59a82c09840c511a6c894e6a2482/tokenizer/tokenizer_config.json",
        "4942d005604266809309cabc9f4e9cb89ce855d59b14681fdc0e1cc62ea26c4c",
    ),
    "qwen3-asr/tokenizer/vocab.json": (
        "https://modelscope.cn/models/zengshuishui/Qwen3-ASR-onnx/resolve/c69fb1666ccb59a82c09840c511a6c894e6a2482/tokenizer/vocab.json",
        "ca10d7e9fb3ed18575dd1e277a2579c16d108e32f27439684afa0e10b1440910",
    ),
}
ALIGNER_REVISION = "2f652af86ae0c73fe189b9429225c908ce4bf020"
ALIGNER_FILES = {
    "config.json": "9dacc5554afee13ac6e300bebb178295ab358d5e8ab500d937741208c961a3b5",
    "tokenizer_config.json": "3ab80063f8511deb9566e6ad438d17b7a6277fcffd52d92854112f19d36bd81c",
    "merges.txt": "8831e4f1a044471340f7c0a83d7bd71306a5b867e95fd870f74d0c5308a904d5",
    "vocab.json": "ca10d7e9fb3ed18575dd1e277a2579c16d108e32f27439684afa0e10b1440910",
    "model.safetensors": "630bcfbaccf2635940bbe94ad5475fd60ee4f47259b62d36deff806d60bcf24c",
}
NEMOTRON_REVISION = "25a90f97f254428d4b30374b76af9c74fdee8327"
NEMOTRON_BUNDLE = "Nemotron3Diarizer_fast128.mlmodelc"
OPENMDW_LICENSE_URL = (
    "https://raw.githubusercontent.com/OpenMDW/OpenMDW/b26b32b34ad2edcc29a7707abb68dcfb25a538c1/1.1/LICENSE.OpenMDW-1.1"
)
NEMOTRON_FILES = {
    "learnable_sil_emb.bin": "d4417b3c0eabdf7c47032fac2b5b5a7ee83d819a6ddda8fd8eaf74e2b5cc4ac7",
    f"{NEMOTRON_BUNDLE}/analytics/coremldata.bin": "a71e06616a3ae7bddef06ce5dfc7fe523a286e489f63a8da2fc4f1e940d560a4",
    f"{NEMOTRON_BUNDLE}/coremldata.bin": "ebcca7245d8d774305752b9f2b79433ad1858f8a06df3b326e0ae6305d981d25",
    f"{NEMOTRON_BUNDLE}/model.mil": "e7c029a46d9f327bec4c47fc34e5d32ee2cec9ce596950af0c403d05146b4ead",
    f"{NEMOTRON_BUNDLE}/weights/weight.bin": "e8c90d2d0e16787a420de6805fd5b7a95c116fac0163208b5bc4d8a9ae459ca4",
}
RESOURCES = ROOT / "VenusTools/iOS/Resources/RecorderModels"


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def fetch(cache, name, url, sha256):
    path = cache / name
    if path.is_file() and digest(path) == sha256:
        return path
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_name(path.name + ".partial")
    subprocess.run(
        ["curl", "--fail", "--location", "--silent", "--show-error", "--retry", "5",
         "--retry-all-errors", "--continue-at", "-", "--connect-timeout", "30",
         "--max-time", "3600", "--output", str(temporary), url],
        check=True,
    )
    if digest(temporary) != sha256:
        temporary.unlink()
        raise ValueError(f"Model checksum did not match: {name}")
    temporary.replace(path)
    return path


def stage_aligner(cache):
    base = f"https://huggingface.co/mlx-community/Qwen3-ForcedAligner-0.6B-4bit/resolve/{ALIGNER_REVISION}"
    sources = {name: fetch(cache, name, f"{base}/{name}", checksum) for name, checksum in ALIGNER_FILES.items()}
    destination = RESOURCES / "Qwen3ForcedAligner06B"
    destination.mkdir(parents=True, exist_ok=True)
    (destination / "verified").unlink(missing_ok=True)
    config = json.loads(sources["tokenizer_config.json"].read_text(encoding="utf-8"))
    byte_level = {"type": "ByteLevel", "add_prefix_space": False, "trim_offsets": True, "use_regex": False}
    # Build the tokenizer before bundling. The app bundle is read-only on iPhone.
    tokenizer = {
        "version": "1.0",
        "added_tokens": [dict(token, id=int(index)) for index, token in
                         sorted(config["added_tokens_decoder"].items(), key=lambda pair: int(pair[0]))],
        "normalizer": {"type": "NFC"},
        "pre_tokenizer": {"type": "Sequence", "pretokenizers": [
            {"type": "Split", "pattern": {"Regex": r"(?i:'s|'t|'re|'ve|'m|'ll|'d)|[^\r\n\p{L}\p{N}]?\p{L}+|\p{N}{1,3}| ?[^\s\p{L}\p{N}]+[\r\n]*|\s*[\r\n]+|\s+(?!\S)|\s+"},
             "behavior": "Isolated", "invert": False},
            byte_level,
        ]},
        "decoder": dict(byte_level, add_prefix_space=True, use_regex=True),
        "model": {
            "type": "BPE", "dropout": None, "unk_token": None, "continuing_subword_prefix": "",
            "end_of_word_suffix": "", "fuse_unk": False, "byte_fallback": False,
            "vocab": json.loads(sources["vocab.json"].read_text(encoding="utf-8")),
            "merges": [line for line in sources["merges.txt"].read_text(encoding="utf-8").split("\n")
                       if line and not line.startswith("#")],
        },
    }
    (destination / "tokenizer.json").write_text(json.dumps(tokenizer, ensure_ascii=False), encoding="utf-8")
    for name in ("config.json", "tokenizer_config.json", "model.safetensors"):
        shutil.copyfile(sources[name], destination / name)
    (destination / "verified").write_text(ALIGNER_REVISION, encoding="utf-8")


def stage_nemotron(cache):
    base = f"https://huggingface.co/FluidInference/nemotron-3-diarization-coreml/resolve/{NEMOTRON_REVISION}"
    destination = RESOURCES / "Nemotron3Diarization"
    destination.mkdir(parents=True, exist_ok=True)
    (destination / "verified").unlink(missing_ok=True)
    for name, checksum in NEMOTRON_FILES.items():
        hub_path = f"monolithic/v2/{name}" if name.startswith(NEMOTRON_BUNDLE + "/") else name
        source = fetch(cache, name, f"{base}/{hub_path}", checksum)
        target = destination / name
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(source, target)
    license_file = fetch(cache, "LICENSE.OpenMDW-1.1", OPENMDW_LICENSE_URL,
                         "2ab44b68365473c112f5092211a38f231cb23e50de68b75a13369adbd76a74df")
    shutil.copyfile(license_file, destination / license_file.name)
    (destination / "NOTICE.txt").write_text(
        "NVIDIA Nemotron 3 Diarization, Core ML fast128 FP16 conversion by FluidInference.\n"
        "Licensed under the OpenMDW License Agreement, version 1.1: https://openmdw.ai/license/\n"
        "Model: https://huggingface.co/nvidia/Nemotron-3-Diarization\n"
        f"Conversion: https://huggingface.co/FluidInference/nemotron-3-diarization-coreml/tree/{NEMOTRON_REVISION}\n",
        encoding="utf-8",
    )
    (destination / "verified").write_text(NEMOTRON_REVISION, encoding="utf-8")


def prepare(cache, aligner_cache):
    cache.mkdir(parents=True, exist_ok=True)
    sources = {name: fetch(cache, name, *source) for name, source in SOURCES.items()}
    RESOURCES.mkdir(parents=True, exist_ok=True)
    for obsolete in ("zipformer-model.int8.onnx", "zipformer-tokens.txt"):
        (RESOURCES / obsolete).unlink(missing_ok=True)
    paths = []
    for name in ("segmentation.int8.onnx", "speaker-embedding.zh.onnx"):
        path = RESOURCES / name
        shutil.copyfile(sources[name], path)
        paths.append(path)
    qwen_dir = RESOURCES / "Qwen3ASR17B"
    qwen_dir.mkdir(parents=True, exist_ok=True)
    for name in SOURCES:
        if not name.startswith("qwen3-asr/"):
            continue
        relative_path = name.removeprefix("qwen3-asr/")
        destination = qwen_dir / relative_path
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(sources[name], destination)
    (qwen_dir / "verified").write_text(QWEN_REVISION, encoding="utf-8")
    shutil.rmtree(RESOURCES / "Qwen3ASR06B", ignore_errors=True)
    paths.extend(qwen_dir / name for name in (
        "conv_frontend.onnx", "encoder.int8.onnx", "decoder.int8.onnx",
        "tokenizer/merges.txt", "tokenizer/tokenizer_config.json", "tokenizer/vocab.json", "verified",
    ))
    total = sum(path.stat().st_size for path in paths)
    diarization_total = sum(path.stat().st_size for path in paths[:2])
    if diarization_total >= 100_000_000:
        raise ValueError(f"Fallback diarization models exceed the 100 MB limit: {diarization_total} bytes")
    stage_aligner(aligner_cache)
    stage_nemotron(cache / "nemotron3-fast128")
    print(f"Staged {len(paths)} offline recording model files ({total:,} bytes, including Qwen3 ASR).")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cache", type=Path, default=ROOT / ".models/recorder-sources")
    parser.add_argument("--aligner-cache", type=Path, default=ROOT / ".models/forced-aligner")
    arguments = parser.parse_args()
    prepare(arguments.cache, arguments.aligner_cache)
