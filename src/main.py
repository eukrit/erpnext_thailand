"""erpnext_thailand — Python entry point.

Reads config from os.environ (populated by Cloud Run --set-secrets, or by
`eval "$(./scripts/load-secrets-into-env.sh)"` for human dev). NEVER reads
secrets from a file on disk - see CLAUDE.md.
"""
from __future__ import annotations
import json
import os
from flask import Flask, jsonify

app = Flask(__name__)


@app.route("/health")
def health():
    return jsonify({"ok": True, "project": "erpnext_thailand"})


@app.route("/")
def root():
    return "erpnext_thailand - scaffolded from claude-template-v4\n"


if __name__ == "__main__":
    port = int(os.environ.get("PORT", "8080"))
    app.run(host="0.0.0.0", port=port)
