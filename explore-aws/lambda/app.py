def handler(event, _context):
    request = event["requestContext"]["http"]

    if request["method"] != "GET":
        return {
            "statusCode": 405,
            "headers": {"allow": "GET", "content-type": "text/plain; charset=utf-8"},
            "body": "Method not allowed",
        }

    if request["path"] != "/":
        return {
            "statusCode": 404,
            "headers": {"content-type": "text/plain; charset=utf-8"},
            "body": "Not found",
        }

    return {
        "statusCode": 200,
        "headers": {"content-type": "text/html; charset=utf-8"},
        "body": """<!doctype html>
<html lang="vi">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Explore AWS Lambda</title>
</head>
<body>
  <main>
    <h1>Xin chào từ AWS Lambda</h1>
    <p>Trang này được phục vụ qua Lambda Function URL.</p>
  </main>
</body>
</html>""",
    }
