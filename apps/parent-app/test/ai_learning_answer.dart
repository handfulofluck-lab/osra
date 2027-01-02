import 'dart:io';

/// The server's answer about AI model learning (#1373), with the signed words from its source, for tests and pictures.
const aiLearningPath = '/v1/me/consents/approval2';
const aiLearningWithdrawPath = '/v1/me/consents/approval2/withdraw';

String aiLearningSigned(String key) {
  final source = File('../../services/api/src/lib/approval2Copy.ts').readAsStringSync();
  return RegExp('\\b$key:\\s*"([^"]+)"').firstMatch(source)!.group(1)!;
}

const aiLearningKeys = [
  'screenTitle', 'expandedNotice', 'trainingContent', 'purposes', 'processingAndProviders', 'deIdentification',
  'retentionAndModels', 'otherPeopleAndLimitations', 'checkboxWording', 'consentButton', 'declineButton', 'withdrawalRoute',
];

Map<String, dynamic> aiLearningAnswer({
  bool offered = true,
  bool? collecting = false,
  String? revision = 'rev-1',
  String? state,
  String? earlier,
  Map<String, dynamic> copy = const {},
}) => {
      'offered': offered,
      if (collecting != null) 'collecting': collecting,
      if (revision != null) 'revision': revision,
      'copy': {
        'noticeVersion': 'approval2-test',
        'locale': 'en',
        for (final key in aiLearningKeys) key: aiLearningSigned(key),
        ...copy,
      },
      'current': state == null ? null : {'effectiveState': state},
      'earlierYes': earlier == null ? null : {'textVersion': earlier},
      'trainingIntakeAvailable': false,
    };
