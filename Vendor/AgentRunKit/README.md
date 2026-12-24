# AgentRunKit for Venus

Vendored from [Tom-Ryder/AgentRunKit v6.1.0](https://github.com/Tom-Ryder/AgentRunKit/tree/v6.1.0) under the included MIT license.

Upstream targets iOS 18 and resolves the optional MLX backend. Venus builds on iOS 17 and uses its own model transport. The local manifest builds the upstream Swift files from `Sources/AgentRunKit/{Core,LLM,MCP,Messages,Tools}` without modification, omitting the optional Observation wrapper `Core/Streaming/AgentStream.swift`. The app consumes the async stream directly. TTS, MLX, Foundation Models and example targets are excluded.

To update, replace these directories and LICENSE from a reviewed release and rerun the package tests and iOS 17 deployment build. Remove this local package when the app can use upstream's deployment target.
