// CloudFront Function (cloudfront-js-2.0), viewer-request, attached ONLY to
// the default (S3) behavior. /api*, /mcp* and /.well-known/* have their own
// behaviors and never reach this function. Paths without a file extension
// are client-side routes and get index.html.
function handler(event) {
  var request = event.request;
  var uri = request.uri;
  if (uri.endsWith("/") || uri.lastIndexOf(".") < uri.lastIndexOf("/")) {
    request.uri = "/index.html";
  }
  return request;
}
