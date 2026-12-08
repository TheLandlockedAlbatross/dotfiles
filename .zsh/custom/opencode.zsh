# OpenCode runs against the local llama-swap model (127.0.0.1:8012); keep it
# from reaching out on its own: no models.dev catalog fetch, no LSP server
# downloads, no self-update.
export OPENCODE_DISABLE_MODELS_FETCH=1
export OPENCODE_DISABLE_LSP_DOWNLOAD=1
export OPENCODE_DISABLE_AUTOUPDATE=1
