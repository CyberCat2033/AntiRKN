import 'package:tunhub_domain/tunhub_domain.dart';
import 'package:tunhub_integrations/tunhub_integrations.dart';
import 'external_url.dart';

PublicationFilePicker createPublicationFilePicker(
  SyncAccessTokenProvider tokens,
) => GoogleDrivePicker(tokens: tokens, openBrowser: openExternalUrl);
