"""HTTP 接口共用的字段校验与可公开错误。"""


class Failure(Exception):
    """(HTTP 状态码, 对外可见的稳定业务错误)"""


def field(body, key, limit, required=True):
    value = body.get(key, None if required else "")
    if not isinstance(value, str) or len(value) > limit or (required and not value.strip()):
        raise Failure(400, "请检查输入内容")
    value.encode("utf-8")
    return value.strip()
