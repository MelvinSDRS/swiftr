# CohereMetal

Cohere Transcribe 2.0 Nano on Metal, from
[BradleyFarquharson/cohere-metal](https://github.com/BradleyFarquharson/cohere-metal)
at `ead347dba237d2b63b3f515e109785ab054b5522`, under its MIT license (`LICENSE`).

Dictation runs it in Swiftr's helper process. Swiftr changed nothing in these files. It left out
the command-line tool, `Probe.swift` (a GEMM timing tool that needs `Float16`, which Intel Macs
lack), the benchmarks and the Python tools. In place of `tools/export.py`, Swiftr turns
Cohere's own `model.safetensors` into the engine's files on the Mac (`CohereConvert` in HerdrKit).
