# jarvis_cognition

Provider-neutral contracts for optional inference. Cognitive tasks describe intended results and locality requirements. The initial scaffold does not invoke models, build prompts from private memory, or dispatch cloud requests. Future adapters may use `inference`, `ollixir_sdk` and `llama_cpp_sdk` without putting those dependencies into the functional core.

Depends on contracts only. Model output is data, never authority.
