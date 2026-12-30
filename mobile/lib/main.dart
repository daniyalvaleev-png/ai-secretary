import 'package:flutter/widgets.dart';

import 'app/app.dart';
import 'shared/api/api_client.dart';

void main() => runApp(SecretaryApp(api: ApiClient()));
