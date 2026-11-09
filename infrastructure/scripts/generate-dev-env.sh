#!/usr/bin/env sh
# Creates the untracked .env used by docker-compose.yml with local development values.
set -eu

cd "$(dirname "$0")/.."

if [ -f .env ]; then
  echo ".env already exists; remove it to generate a new one." >&2
  exit 1
fi

docker run --rm node:20.19-alpine node -e '
const crypto = require("crypto");
const { privateKey } = crypto.generateKeyPairSync("rsa", {
  modulusLength: 2048,
  publicKeyEncoding: { type: "spki", format: "pem" },
  privateKeyEncoding: { type: "pkcs8", format: "pem" },
});
const account = {
  type: "service_account",
  project_id: "local-dev",
  private_key_id: crypto.randomBytes(20).toString("hex"),
  private_key: privateKey,
  client_email: "local-dev@local-dev.iam.gserviceaccount.com",
  client_id: "000000000000000000000",
};
console.log("DB_NAME=falco");
console.log("DB_USER=falco");
console.log("DB_PASSWORD=" + crypto.randomBytes(24).toString("hex"));
console.log("GOOGLE_SERVICE_ACCOUNT_JSON=\x27" + JSON.stringify(account) + "\x27");
' > .env

echo ".env created."
