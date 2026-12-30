import json
import os
import re
from http.server import BaseHTTPRequestHandler
from urllib.parse import parse_qs, urlparse

import boto3
from botocore.exceptions import ClientError

BUCKET = "df-2021"
REGION = "us-east-1"
KEY_PREFIX = "Data/DanReps/exers"

# The user ID becomes part of the S3 key, so it may only hold characters an Apple user ID (or a
# plain test name) can have. Without this a userId with "/" in it could read or write other keys
# under the prefix.
_USER_ID_RE = re.compile(r"^[A-Za-z0-9._@+-]{1,128}$")
# Vercel refuses bodies over 4.5 MB anyway; this stops a huge Content-Length being read at all.
MAX_BODY_BYTES = 4 * 1024 * 1024

_s3 = None


def _get_s3():
    global _s3
    if _s3 is None:
        key = os.environ.get("S3_ACCESS_KEY_ID")
        secret = os.environ.get("S3_SECRET_ACCESS_KEY")
        if key and secret:
            _s3 = boto3.client("s3", region_name=REGION,
                               aws_access_key_id=key,
                               aws_secret_access_key=secret)
        else:
            _s3 = boto3.client("s3", region_name=REGION)
    return _s3


class handler(BaseHTTPRequestHandler):
    def _send_json(self, status_code, body):
        self.send_response(status_code)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(json.dumps(body).encode("utf-8"))

    def _check_auth(self):
        api_key = self.headers.get("X-API-Key", "")
        parsed = urlparse(self.path)
        qs = parse_qs(parsed.query)
        user_id = qs.get("userId", [None])[0]
        if not user_id or api_key != user_id:
            self._send_json(401, {"error": "Unauthorized Bozo"})
            return False
        if not _USER_ID_RE.match(user_id):
            self._send_json(400, {"error": "Bad userId Bozo"})
            return False
        return True

    def _get_user_id(self):
        parsed = urlparse(self.path)
        qs = parse_qs(parsed.query)
        user_id = qs.get("userId", [None])[0]
        if not user_id:
            self._send_json(400, {"error": "userId required Bozo"})
            return None
        return user_id

    def do_GET(self):
        if not self._check_auth():
            return
        user_id = self._get_user_id()
        if not user_id:
            return

        # The key is not printed: the user ID is also the API key.
        s3_key = f"{KEY_PREFIX}{user_id}.json"
        try:
            obj = _get_s3().get_object(Bucket=BUCKET, Key=s3_key)
            body = obj["Body"].read().decode("utf-8")
            data = json.loads(body)
        except ClientError as e:
            if e.response["Error"]["Code"] == "NoSuchKey":
                # The app treats this exact answer (404 with an "error" field) as "new user".
                self._send_json(404, {"error": "Not found Bozo"})
            else:
                print("S3 read failed: " + e.response["Error"]["Code"])
                self._send_json(502, {"error": "Storage error Bozo"})
            return
        except ValueError:
            print("Stored file is not valid JSON")
            self._send_json(500, {"error": "Stored data is corrupt Bozo"})
            return
        self._send_json(200, data)

    def do_PUT(self):
        if not self._check_auth():
            return
        user_id = self._get_user_id()
        if not user_id:
            return

        s3_key = f"{KEY_PREFIX}{user_id}.json"
        try:
            content_length = int(self.headers.get("Content-Length", 0))
        except ValueError:
            content_length = -1
        if content_length <= 0:
            self._send_json(400, {"error": "Body required Bozo"})
            return
        if content_length > MAX_BODY_BYTES:
            self._send_json(413, {"error": "Too big Bozo"})
            return
        try:
            data = json.loads(self.rfile.read(content_length).decode("utf-8"))
        except ValueError:
            self._send_json(400, {"error": "Body is not JSON Bozo"})
            return
        # This PUT replaces the user's whole history, so only accept something shaped like it.
        # A stray body (null, [], an error object) used to overwrite the file.
        if not isinstance(data, dict) or not isinstance(data.get("ExerItems"), list):
            self._send_json(400, {"error": "Not workout data Bozo"})
            return
        try:
            _get_s3().put_object(
                Bucket=BUCKET,
                Key=s3_key,
                Body=json.dumps(data),
                ContentType="application/json",
            )
        except ClientError as e:
            print("S3 write failed: " + e.response["Error"]["Code"])
            self._send_json(502, {"error": "Storage error Bozo"})
            return
        self._send_json(200, {"success": True})
