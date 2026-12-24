import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'mobile_build_locale.dart';

/// Deletes the signed-in account through the existing AppFlowy Cloud endpoint.
/// The server removes the GoTrue identity and owned workspaces; the client must
/// only clear its local session after the server confirms success.
Future<void> deleteOpenMuseAccount({
  OpenMuseStrings? strings,
  required Uri cloudOrigin,
  required Future<String?> Function() accessToken,
  required bool Function() isCurrentAccount,
  void Function()? networkGuard,
  HttpClient? client,
}) async {
  final labels = strings ?? OpenMuseStrings.fallback;
  final expired = AccountDeletionException(
    labels.mobileYourSessionHasExpiredSignInAgainAnd9fd9856b(),
  );
  final unconfirmed = AccountDeletionException(
    labels.mobileTheServerDidNotConfirmAccountDeletio6b42db38(),
  );
  if (cloudOrigin.host.isEmpty ||
      cloudOrigin.userInfo.isNotEmpty ||
      (cloudOrigin.scheme != 'https' &&
          !(cloudOrigin.scheme == 'http' &&
              (cloudOrigin.host == '127.0.0.1' ||
                  cloudOrigin.host == 'localhost')))) {
    throw AccountDeletionException(
      labels.mobileTheAccountServiceUrlIsNotSecureThe656db052(),
    );
  }
  if (!isCurrentAccount()) throw expired;
  networkGuard?.call();
  final token = await accessToken();
  if (token == null || token.isEmpty || !isCurrentAccount()) throw expired;

  final ownedClient = client == null;
  final httpClient = client ?? HttpClient();
  try {
    final uri = cloudOrigin.resolve('/api/user');
    final request = await httpClient
        .deleteUrl(uri)
        .timeout(const Duration(seconds: 20));
    try {
      networkGuard?.call();
      if (!isCurrentAccount()) throw expired;
    } catch (_) {
      request.abort();
      request.done.ignore();
      rethrow;
    }
    request.followRedirects = false;
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    request.headers.set(HttpHeaders.acceptHeader, 'application/json');
    final response = await request.close().timeout(const Duration(seconds: 30));
    final bytes = <int>[];
    await response
        .forEach((chunk) {
          if (bytes.length + chunk.length > 16384) throw unconfirmed;
          bytes.addAll(chunk);
        })
        .timeout(
          const Duration(seconds: 15),
          onTimeout: () {
            request.abort();
            throw unconfirmed;
          },
        );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw AccountDeletionException(
        labels.mobileTheDeletionRequestDidNotCompleteHttp82b79147(
          value1: response.statusCode,
        ),
      );
    }
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! Map<String, dynamic> || decoded['code'] != 0) {
      throw unconfirmed;
    }
  } on TimeoutException {
    throw unconfirmed;
  } on IOException {
    throw unconfirmed;
  } on FormatException {
    throw unconfirmed;
  } finally {
    if (ownedClient) httpClient.close(force: true);
  }
}

final class AccountDeletionException implements Exception {
  const AccountDeletionException(this.message);
  final String message;

  @override
  String toString() => message;
}
