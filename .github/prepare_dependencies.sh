set -eu
# download openssl
curl -fLO https://github.com/krzyzanowskim/OpenSSL/releases/download/3.6.5000/OpenSSL.xcframework.zip
echo "f50188506490c643715489217d32e458d06cee5579399ff616f0ce2038169fea  OpenSSL.xcframework.zip" | shasum -a 256 -c -
unzip OpenSSL.xcframework.zip
rm OpenSSL.xcframework.zip
mv OpenSSL.xcframework Dependencies/OpenSSL.xcframework