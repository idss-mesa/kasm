#!/usr/bin/python3 -I
"""http-probe.py URL [METHOD [JSON-BODY]] — one HTTP request, no proxy, no TLS.

Helper of oubliette/test-oubliette.sh. The Oubliette images have no curl or
wget, and a container started with --network none has no published port, so
the test feeds this file to `docker exec -i ... /usr/bin/python3 -I -` and
probes from inside. Prints "<status> <first 600 bytes of the body>" on one
line; status 000 means no HTTP answer (the error text follows). Always exits 0:
the caller judges the status.
"""
import sys
import urllib.error
import urllib.request

url = sys.argv[1]
method = sys.argv[2] if len(sys.argv) > 2 else "GET"
body = sys.argv[3].encode() if len(sys.argv) > 3 else None

opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
request = urllib.request.Request(url, data=body, method=method,
                                 headers={"Content-Type": "application/json"} if body else {})


def show(status, data):
    text = data[:600].decode("utf-8", "replace").replace("\n", " ").replace("\r", " ")
    print("%s %s" % (status, text))


try:
    with opener.open(request, timeout=20) as answer:
        show(answer.status, answer.read(600))
except urllib.error.HTTPError as err:
    show(err.code, err.read(600))
except Exception as err:  # noqa: BLE001 - refused, reset, timeout: all "no answer"
    show("000", repr(err).encode())
