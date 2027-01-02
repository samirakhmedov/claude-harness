import json

import flask


def report(entries):
    return flask.Response(json.dumps(entries))
