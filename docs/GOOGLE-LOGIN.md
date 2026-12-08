# Google Login

Fluxgate uses the generic OIDC provider built into QuantumNous new-api for Google sign-in. Google is therefore configured in new-api's OIDC settings; it is not a separate Google-specific integration in the website.

## Values to use

- Authorized JavaScript origin: `https://fluxgate.tech`
- Authorized redirect URI: `https://fluxgate.tech/oauth/oidc`
- Discovery document: `https://accounts.google.com/.well-known/openid-configuration`
- Authorization endpoint: `https://accounts.google.com/o/oauth2/v2/auth`
- Token endpoint: `https://oauth2.googleapis.com/token`
- Userinfo endpoint: `https://openidconnect.googleapis.com/v1/userinfo`

The redirect URI must match exactly in Google Cloud Console and in the browser flow.

## Google Cloud Console setup

1. Create or select a Google Cloud project.
2. Open **APIs & Services > OAuth consent screen**. Select **External**, set the app name and support email, add `fluxgate.tech` as an authorized domain, and add the `openid`, `email`, and `profile` scopes.
3. Complete the consent-screen setup and publish the app to production when it is ready for users outside the test-user list.
4. Open **APIs & Services > Credentials > Create Credentials > OAuth client ID**. Choose **Web application**.
5. Add `https://fluxgate.tech` under Authorized JavaScript origins and `https://fluxgate.tech/oauth/oidc` under Authorized redirect URIs. Create the client and copy its client ID and client secret.
6. In the Fluxgate admin UI, open [System Settings > Auth](https://fluxgate.tech/system-settings/auth), then the **OAuth** section and its **OIDC** block. The fields map directly to the `oidc.*` option keys below.
7. On the live server, the non-secret values are already pre-filled: display name `Google`, the well-known URL, and all three endpoints. Leave `oidc.enabled` off while adding the credentials; paste only the Client ID and Client Secret, turn on OIDC, and save.

## new-api option keys

Configure these entries in new-api's options table:

- `oidc.enabled`
- `oidc.display_name`
- `oidc.client_id`
- `oidc.client_secret`
- `oidc.well_known`
- `oidc.authorization_endpoint`
- `oidc.token_endpoint`
- `oidc.user_info_endpoint`

Set `oidc.display_name` to `Google` for the expected sign-in label. The well-known URL can provide the endpoint metadata; explicit endpoint values are available when an override is needed.

Google users receive an auto-generated new-api username when their account is created. While the Google OAuth consent screen is in **Testing** mode, only users listed as test users can sign in; publish it to production for broader access.

Never commit the Google client secret to this repository, configuration files, or browser code.
