class ApiFailure implements Exception {
  const ApiFailure(this.status, this.message);
  final int status;
  final String message;

  @override
  String toString() => message;
}
