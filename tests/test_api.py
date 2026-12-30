"""Tests for api/data.py. No network and no AWS: boto3 is replaced by a stub and S3 by a dict.

Run from the repo root:  python3 -m unittest discover -s tests -v
"""
import io
import json
import os
import sys
import types
import unittest


class ClientError(Exception):
    def __init__(self, code):
        super().__init__(code)
        self.response = {"Error": {"Code": code}}


# Stand-ins so the module imports without boto3 installed.
_boto3 = types.ModuleType("boto3")
_boto3.client = lambda *a, **k: None
_botocore = types.ModuleType("botocore")
_exceptions = types.ModuleType("botocore.exceptions")
_exceptions.ClientError = ClientError
sys.modules["boto3"] = _boto3
sys.modules["botocore"] = _botocore
sys.modules["botocore.exceptions"] = _exceptions

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "api"))
import data  # noqa: E402


class FakeS3:
    def __init__(self):
        self.objects = {}
        self.fail = None

    def get_object(self, Bucket, Key):
        if self.fail:
            raise ClientError(self.fail)
        if Key not in self.objects:
            raise ClientError("NoSuchKey")
        return {"Body": io.BytesIO(self.objects[Key].encode("utf-8"))}

    def put_object(self, Bucket, Key, Body, ContentType):
        if self.fail:
            raise ClientError(self.fail)
        self.objects[Key] = Body


def call(method, path, headers=None, body=b""):
    """Run one request through the handler without a socket. Returns (status, json)."""
    h = data.handler.__new__(data.handler)
    h.path = path
    h.headers = dict(headers or {})
    h.rfile = io.BytesIO(body)
    h.wfile = io.BytesIO()
    status = []
    h.send_response = lambda code, message=None: status.append(code)
    h.send_header = lambda k, v: None
    h.end_headers = lambda: None
    getattr(h, "do_" + method)()
    return status[0], json.loads(h.wfile.getvalue().decode("utf-8"))


def put(user, payload, key=None, length=None):
    raw = payload if isinstance(payload, bytes) else json.dumps(payload).encode("utf-8")
    headers = {"X-API-Key": key if key is not None else user,
               "Content-Length": str(len(raw) if length is None else length)}
    return call("PUT", f"/api/data?userId={user}", headers, raw)


class ApiTests(unittest.TestCase):
    def setUp(self):
        self.s3 = FakeS3()
        data._s3 = self.s3

    def test_round_trip(self):
        doc = {"ExerItems": [{"Name": "BB Bench"}], "Interval": 60}
        self.assertEqual(put("001.abc.99", doc), (200, {"success": True}))
        self.assertIn("Data/DanReps/exers001.abc.99.json", self.s3.objects)
        status, got = call("GET", "/api/data?userId=001.abc.99", {"X-API-Key": "001.abc.99"})
        self.assertEqual((status, got), (200, doc))

    def test_new_user_gets_404_with_error_field(self):
        # The app reads exactly this as "new user, start from the defaults".
        status, got = call("GET", "/api/data?userId=nobody", {"X-API-Key": "nobody"})
        self.assertEqual(status, 404)
        self.assertIn("error", got)

    def test_wrong_or_missing_key_is_refused(self):
        self.assertEqual(call("GET", "/api/data?userId=a", {"X-API-Key": "b"})[0], 401)
        self.assertEqual(call("GET", "/api/data?userId=a", {})[0], 401)
        self.assertEqual(call("GET", "/api/data", {"X-API-Key": ""})[0], 401)
        self.assertEqual(put("a", {"ExerItems": []}, key="b")[0], 401)
        self.assertEqual(self.s3.objects, {})

    def test_user_id_cannot_reach_other_keys(self):
        for bad in ("../x", "a/b", "a%2Fb", "a%00b", "x" * 200):
            status, _ = call("GET", f"/api/data?userId={bad}", {"X-API-Key": bad.replace("%2F", "/").replace("%00", "\x00")})
            self.assertEqual(status, 400, bad)
        self.assertEqual(put("a%2F..%2Fb", {"ExerItems": []}, key="a/../b")[0], 400)
        self.assertEqual(self.s3.objects, {})

    def test_put_refuses_anything_that_is_not_workout_data(self):
        self.s3.objects["Data/DanReps/exersu1.json"] = '{"ExerItems": [1]}'
        for bad in (b"null", b"[]", b"{}", b'{"error": "x"}', b'{"ExerItems": null}', b"not json", b"\xff\xfe"):
            self.assertEqual(put("u1", bad)[0], 400, bad)
        self.assertEqual(put("u1", b"", length=0)[0], 400)
        self.assertEqual(put("u1", b"{}", length="abc")[0], 400)
        self.assertEqual(put("u1", b"{}", length=data.MAX_BODY_BYTES + 1)[0], 413)
        # The stored history is untouched by all of the above.
        self.assertEqual(self.s3.objects["Data/DanReps/exersu1.json"], '{"ExerItems": [1]}')

    def test_storage_errors_are_answers_not_crashes(self):
        self.s3.fail = "AccessDenied"
        self.assertEqual(call("GET", "/api/data?userId=u1", {"X-API-Key": "u1"})[0], 502)
        self.assertEqual(put("u1", {"ExerItems": []})[0], 502)

    def test_corrupt_stored_file(self):
        self.s3.objects["Data/DanReps/exersu1.json"] = "{not json"
        self.assertEqual(call("GET", "/api/data?userId=u1", {"X-API-Key": "u1"})[0], 500)


if __name__ == "__main__":
    unittest.main()
