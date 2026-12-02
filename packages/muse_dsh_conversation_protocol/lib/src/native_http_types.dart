final class DshHttpResponse {
  const DshHttpResponse(this.statusCode, this.headers, this.stream);
  final int statusCode;
  final Map<String, String> headers;
  final Stream<List<int>> stream;
}
