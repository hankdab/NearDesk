#!/bin/sh
set -eu
umask 077
mkdir -p .build
dir=$(mktemp -d .build/lab.XXXXXXXX)
cd "$dir"
mkdir phone host wrong
openssl req -new -newkey rsa:2048 -nodes -keyout root.key -subj /CN=NearDesk-Lab -out root.req 2>/dev/null
printf 'basicConstraints=critical,CA:TRUE\nkeyUsage=critical,keyCertSign,cRLSign\n' > ext
openssl x509 -req -in root.req -signkey root.key -days 2 -extfile ext -out root.crt
for role in phone host wrong; do
  purpose=clientAuth
  if [ "$role" = host ]; then purpose=serverAuth; fi
  openssl req -new -newkey rsa:2048 -nodes -keyout "$role.key" -subj "/CN=$role" -out "$role.req" 2>/dev/null
  printf 'basicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature,keyEncipherment\nextendedKeyUsage=%s\nsubjectAltName=DNS:localhost,IP:127.0.0.1\n' "$purpose" > ext
  openssl x509 -req -in "$role.req" -CA root.crt -CAkey root.key -CAcreateserial -days 1 -extfile ext -out "$role.crt"
  openssl pkcs12 -export -in "$role.crt" -inkey "$role.key" -passout pass:lab-only -out "$role/local.p12"
  openssl x509 -in root.crt -outform DER -out "$role/root.der"
done
openssl x509 -in phone.crt -outform DER -out host/peer.der
openssl x509 -in host.crt -outform DER -out phone/peer.der
cp phone/peer.der wrong/peer.der
rm root.key phone.key host.key wrong.key
printf '%s\n' "${dir##*/}" > ../current-lab
