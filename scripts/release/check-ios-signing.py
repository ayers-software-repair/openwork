#!/usr/bin/env python3
# Copyright Ayers Electronics Inc. All rights reserved.
"""Checks on Linux that the iPhone certificate and profile will sign this app for the store.

Reads the same secrets as the Mac build. Prints results only, never a value from a secret.
"""
import base64
import datetime
import os
import plistlib
import subprocess
import sys

BUNDLE = "repair.ayers.howland"


def stop(reason):
    print(f"::error::iPhone signing: {reason}")
    sys.exit(1)


def openssl(*args, data):
    return subprocess.run(["openssl", *args], input=data, capture_output=True, check=False)


values = {}
for name in ("APPLE_CERT_P12_BASE64", "APPLE_CERT_PASSWORD", "APPLE_PROVISIONING_PROFILE_BASE64", "APPLE_TEAM_ID"):
    values[name] = os.environ.get(name, "")
    if not values[name]:
        stop(f"{name} is missing")

package = base64.b64decode(values["APPLE_CERT_P12_BASE64"])
for legacy in ([], ["-legacy"]):
    found = openssl("pkcs12", *legacy, "-clcerts", "-nokeys", "-passin", "env:APPLE_CERT_PASSWORD", data=package)
    key = openssl("pkcs12", *legacy, "-nocerts", "-noenc", "-passin", "env:APPLE_CERT_PASSWORD", data=package)
    if found.returncode == 0 and key.returncode == 0:
        break
else:
    stop("the certificate does not open with its password")
if b"PRIVATE KEY" not in key.stdout:
    stop("the certificate has no private key")
certificate = openssl("x509", "-outform", "DER", data=found.stdout).stdout
subject = openssl("x509", "-noout", "-subject", data=found.stdout).stdout.decode()
if "Apple Distribution" not in subject or values["APPLE_TEAM_ID"] not in subject:
    stop("the certificate is not this team's Apple Distribution certificate")
if openssl("x509", "-noout", "-checkend", str(30 * 86400), data=found.stdout).returncode:
    stop("the certificate ends within 30 days")

raw = openssl("smime", "-verify", "-noverify", "-inform", "DER", data=base64.b64decode(values["APPLE_PROVISIONING_PROFILE_BASE64"]))
if raw.returncode:
    stop("the profile cannot be read")
profile = plistlib.loads(raw.stdout)
rights = profile["Entitlements"]
if rights.get("application-identifier") != f"{values['APPLE_TEAM_ID']}.{BUNDLE}":
    stop("the profile is for a different app")
if profile["ExpirationDate"] < datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None) + datetime.timedelta(days=30):
    stop("the profile ends within 30 days")
if rights.get("get-task-allow") or "ProvisionedDevices" in profile or profile.get("ProvisionsAllDevices"):
    stop("the profile is not for the App Store")
if certificate not in profile["DeveloperCertificates"]:
    stop("the profile does not include this certificate")
if "iOS" not in profile.get("Platform", []):
    stop("the profile is not for iPhone")
print(f"The certificate and store profile match for {BUNDLE}. The profile is good until {profile['ExpirationDate']:%d %B %Y}.")
