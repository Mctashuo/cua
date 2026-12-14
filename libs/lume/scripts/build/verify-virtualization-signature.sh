#!/bin/sh
set -eu

# Signature validity alone does not guarantee that Virtualization.framework
# can use this executable. Check the final signature after all signing steps.
target=${1:?Usage: verify-virtualization-signature.sh BINARY_OR_APP}
codesign --verify --deep --strict "$target"
entitlement=$(codesign --display --entitlements - --xml "$target" |
  plutil -extract 'com\.apple\.security\.virtualization' raw -expect bool -o - -) || {
  echo "Error: $target is missing the com.apple.security.virtualization entitlement." >&2
  exit 1
}
if [ "$entitlement" != true ]; then
  echo "Error: $target requires com.apple.security.virtualization=true." >&2
  exit 1
fi
