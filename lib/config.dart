class AppConfig {
  static const appName = 'MyBooks';
  static const version = '0.2.1';
  static const devNoAuth = false;
  static const apiBaseUrl = 'https://mybooks-server.rpeak.org';
  static const webBaseUrl = 'https://mybooks.rpeak.org';
  static const privacyUrl = 'https://mybooks.rpeak.org/privacy.html';
  static const termsUrl = 'https://mybooks.rpeak.org/terms.html';

  // Authentik OIDC (Public PKCE client)
  static const authIssuer = 'https://auth.rpeak.org/application/o/mybooks/';
  static const authDiscoveryUrl =
      'https://auth.rpeak.org/application/o/mybooks/.well-known/openid-configuration';
  static const authClientId = 'tlbORnLlEo4mrlNMlXmMung6BEgycKnOXr5sPeqD';
  static const mobileRedirectUri = 'org.rpeak.mybooks://callback';
  static const scopes = ['openid', 'profile', 'email', 'offline_access'];
}
