import os
import time

import requests
from flask import Flask, jsonify, render_template_string

app = Flask(__name__)

VAULT_ADDR = os.environ.get("VAULT_ADDR", "https://vault.vault.svc:8200")
VAULT_CACERT = os.environ.get("VAULT_CACERT", "/vault/tls/ca.crt")
VAULT_ROLE_ID = os.environ.get("VAULT_ROLE_ID", "")
VAULT_SECRET_ID = os.environ.get("VAULT_SECRET_ID", "")
SECRET_PATH = os.environ.get("VAULT_SECRET_PATH", "secret/data/demo/config")

_token = {"value": None, "expires": 0.0}

PAGE = """<!doctype html>
<html lang="fr">
<head>
<meta charset="utf-8">
<title>Groupe 20 - Vault PKI demo</title>
<style>
 body{font-family:system-ui,sans-serif;background:#0f172a;color:#e2e8f0;margin:0;padding:40px}
 .card{max-width:760px;margin:auto;background:#1e293b;border-radius:14px;padding:28px}
 h1{margin-top:0;font-size:22px}
 code{background:#0f172a;padding:2px 6px;border-radius:6px}
 .ok{color:#4ade80}.warn{color:#fbbf24}
 ul{line-height:1.9}
</style>
</head>
<body>
<div class="card">
  <h1>Groupe 20 &mdash; Gestion centralisee des secrets et certificats</h1>
  <p>Cette page est servie en <b>HTTPS</b> avec un certificat emis par <b>HashiCorp Vault</b>
     via <b>cert-manager</b>.</p>
  <ul>
    <li>Pod : <code>{{ pod }}</code></li>
    <li>Certificat : <code>{{ issuer }}</code></li>
    <li>Secret Vault : <code>{{ secret_path }}</code></li>
  </ul>
  <p>Endpoints : <code>/healthz</code> &middot; <code>/secret</code> &middot; <code>/pki</code></li>
</div>
</body>
</html>"""


def _vault_token():
    if _token["value"] and _token["expires"] > time.time() + 30:
        return _token["value"]

    resp = requests.post(
        f"{VAULT_ADDR}/v1/auth/approle/login",
        json={"role_id": VAULT_ROLE_ID, "secret_id": VAULT_SECRET_ID},
        verify=VAULT_CACERT,
        timeout=10,
    )
    resp.raise_for_status()
    auth = resp.json()["auth"]
    _token["value"] = auth["client_token"]
    _token["expires"] = time.time() + auth["lease_duration"]
    return _token["value"]


def _vault_get(path):
    resp = requests.get(
        f"{VAULT_ADDR}/v1/{path}",
        headers={"X-Vault-Token": _vault_token()},
        verify=VAULT_CACERT,
        timeout=10,
    )
    resp.raise_for_status()
    return resp.json()


@app.get("/")
def index():
    return render_template_string(
        PAGE,
        pod=os.environ.get("HOSTNAME", "inconnu"),
        issuer=os.environ.get("CERT_ISSUER", "GRP20 Intermediate CA"),
        secret_path=SECRET_PATH,
    )


@app.get("/healthz")
def healthz():
    return jsonify(status="ok"), 200


@app.get("/secret")
def secret():
    try:
        data = _vault_get(SECRET_PATH)["data"]["data"]
    except requests.HTTPError as exc:
        return jsonify(error="vault", detail=str(exc)), 502
    return jsonify(
        path=SECRET_PATH,
        keys=sorted(data.keys()),
        values={k: "*" * len(str(v)) for k, v in data.items()},
    )


@app.get("/pki")
def pki():
    try:
        chain = _vault_get("pki_int/cert/ca_chain")["data"]["ca_chain"]
    except requests.HTTPError as exc:
        return jsonify(error="vault", detail=str(exc)), 502

    if isinstance(chain, str):
        count = chain.count("BEGIN CERTIFICATE")
    else:
        count = len(chain)
    return jsonify(intermediate_ca_count=count)


if __name__ == "__main__":
    app.run(host="0.0.0.0", port=int(os.environ.get("PORT", "8080")))
