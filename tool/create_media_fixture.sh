#!/usr/bin/env bash
set -euo pipefail

umask 077
root="${1:-${XDG_CACHE_HOME:-$HOME/.cache}/tvbox-ipa-367-media-fixture}"
mkdir -p "$root/media" "$root/hls"
chmod 700 "$root" "$root/media" "$root/hls"

openssl req -x509 -newkey rsa:2048 -nodes -keyout "$root/root-ca.key" \
  -out "$root/root-ca.crt" -days 30 -subj '/CN=TVBox Local QA Root' \
  -addext 'basicConstraints=critical,CA:TRUE' \
  -addext 'keyUsage=critical,keyCertSign,cRLSign'
openssl req -newkey rsa:2048 -nodes -keyout "$root/server.key" \
  -out "$root/server.csr" -subj '/CN=10.0.2.2' \
  -addext 'subjectAltName=IP:10.0.2.2' \
  -addext 'extendedKeyUsage=serverAuth'
openssl x509 -req -in "$root/server.csr" -CA "$root/root-ca.crt" \
  -CAkey "$root/root-ca.key" -CAcreateserial -out "$root/server.crt" \
  -days 30 -copy_extensions copy
openssl verify -CAfile "$root/root-ca.crt" -verify_ip 10.0.2.2 "$root/server.crt"

ffmpeg -hide_banner -loglevel error -y \
  -f lavfi -i 'testsrc2=size=640x360:rate=24' \
  -f lavfi -i 'sine=frequency=440:sample_rate=44100' \
  -t 20 -c:v libx264 -preset ultrafast -pix_fmt yuv420p \
  -c:a aac -movflags +faststart "$root/media/test.mp4"
ffmpeg -hide_banner -loglevel error -y \
  -i "$root/media/test.mp4" -c copy -hls_time 4 \
  -hls_playlist_type vod -hls_segment_filename "$root/hls/segment%03d.ts" \
  "$root/hls/index.m3u8"

printf 'Local QA root CA: %s/root-ca.crt\n' "$root"
printf 'HTTPS leaf certificate: %s/server.crt\n' "$root"
printf 'HTTPS private key: %s/server.key\n' "$root"
