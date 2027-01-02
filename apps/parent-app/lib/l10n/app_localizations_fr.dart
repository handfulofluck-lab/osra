// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for French (`fr`).
class AppLocalizationsFr extends AppLocalizations {
  AppLocalizationsFr([String locale = 'fr']) : super(locale);

  @override
  String get appName => 'OSRA';

  @override
  String get deleteAccountTitle => 'Supprimer le compte';

  @override
  String get deleteAccountFamilyWarning =>
      'Cela supprime toute votre famille : chaque enfant, chaque appareil et tous les autres parents. Cette action est irréversible.';

  @override
  String get deleteAccountSelfWarning =>
      'Cela supprime votre compte et vous déconnecte. La famille et ses enfants restent.';

  @override
  String get deleteAccountFamilyStopsTitle => 'Ce qui est supprimé';

  @override
  String get deleteAccountFamilyStopsData =>
      'Données de chaque enfant : historique de localisation, activité sur les applications et le Web et analyses de chat.';

  @override
  String get deleteAccountFamilyStopsDevices =>
      'Chaque appareil associé est dissocié et OSRA Kids cesse la surveillance.';

  @override
  String get deleteAccountFamilyStopsParents =>
      'Le compte de tous les parents, y compris le vôtre.';

  @override
  String get deleteAccountSelfStopsTitle => 'Ce qui est supprimé';

  @override
  String get deleteAccountSelfStopsAccount =>
      'Votre compte et vos identifiants de connexion. La famille continue de fonctionner sans vous.';

  @override
  String get deleteAccountSelfStopsFamilyKept =>
      'Les enfants restent surveillés par le reste de la famille.';

  @override
  String deleteAccountTypeEmail(String email) {
    return 'Saisissez votre adresse e-mail pour confirmer : $email';
  }

  @override
  String get deleteAccountTypeHint => 'La suppression est irréversible.';

  @override
  String get deleteAccountSubmit => 'Supprimer le compte';

  @override
  String get deleteAccountBusy => 'Suppression…';

  @override
  String get deleteAccountPasswordRequired =>
      'Entrez votre mot de passe. Un code seul ne peut pas supprimer un compte.';

  @override
  String get deleteAccountReauthFailed =>
      'Ce mot de passe ou code n’a pas été accepté. Rien n’a été supprimé.';

  @override
  String get deleteAccountConsentHeld =>
      'Vous détenez des preuves de consentement pour un enfant d’une autre famille ; ce compte ne peut donc pas encore être supprimé.';

  @override
  String get deleteAccountOnlyOwner =>
      'Seul le propriétaire de la famille peut supprimer la famille.';

  @override
  String get deleteAccountOwnerMustUseFamily =>
      'Ce compte est propriétaire de la famille, alors utilisez plutôt la suppression de la famille.';

  @override
  String get deleteAccountLoadFailed =>
      'Impossible de charger votre famille. Vérifiez votre connexion et réessayez.';

  @override
  String get deleteAccountFailed =>
      'Impossible de supprimer votre compte. Vérifiez votre connexion et réessayez.';

  @override
  String get cancel => 'Annuler';

  @override
  String get save => 'Enregistrer';

  @override
  String get add => 'Ajouter';

  @override
  String get continueLabel => 'Poursuivre';

  @override
  String get close => 'Fermer';

  @override
  String get tryAgain => 'Réessayer';

  @override
  String get retry => 'Réessayer';

  @override
  String get dismiss => 'Ignorer';

  @override
  String get system => 'Système';

  @override
  String get light => 'Clair';

  @override
  String get dark => 'Sombre';

  @override
  String get english => 'Anglais';

  @override
  String get arabic => 'العربية';

  @override
  String get unknown => 'Inconnu';

  @override
  String get never => 'jamais';

  @override
  String get timeUnknown => 'Heure inconnue';

  @override
  String get saving => 'Enregistrement…';

  @override
  String minutesShort(int minutes) {
    return '$minutes min';
  }

  @override
  String get appTagline => 'OSRA — contrôle parental pour votre famille';

  @override
  String get serverLabel => 'Serveur';

  @override
  String get serverHint => 'http://host:port';

  @override
  String serverShown(String url) {
    return 'Serveur : $url';
  }

  @override
  String get invalidServer =>
      'Saisissez une adresse de serveur valide, par exemple http://serveur.exemple:3000.';

  @override
  String get emailLabel => 'Adresse électronique';

  @override
  String get passwordLabel => 'Mot de passe';

  @override
  String get accountPasswordLabel => 'Mot de passe du compte OSRA';

  @override
  String get accountPasswordNotPin => 'Pas le code parental.';

  @override
  String get mfaLoginStepTitle => 'Saisissez votre code à 6 chiffres';

  @override
  String get mfaLoginStepBody =>
      'La vérification en deux étapes est activée pour ce compte. Ouvrez votre application d’authentification et saisissez le code affiché pour OSRA.';

  @override
  String get mfaLoginVerify => 'Vérifier';

  @override
  String get mfaLoginBack => 'Utiliser un autre compte';

  @override
  String get mfaLoginCodeWrong =>
      'Ce code n’a pas été accepté. Saisissez le code le plus récent de votre application.';

  @override
  String get signIn => 'Se connecter';

  @override
  String get createAccount => 'Créer un compte';

  @override
  String get consentRequired =>
      'Pour créer un compte, veuillez cocher cette case.';

  @override
  String get familyNameLabel => 'Nom de la famille';

  @override
  String get yourNameLabel => 'Votre nom';

  @override
  String get regionLabel => 'Région';

  @override
  String get regionUS => 'États-Unis';

  @override
  String get regionEU => 'Union européenne';

  @override
  String get regionUK => 'Royaume-Uni';

  @override
  String get regionOther => 'Autre';

  @override
  String get register => 'S’inscrire';

  @override
  String get registerFieldsHint =>
      'Utilise l’e-mail et le mot de passe ci-dessus. Le mot de passe nécessite au moins 12 caractères.';

  @override
  String get registerPasswordTooShort =>
      'Le mot de passe est trop court. Utilisez au moins 12 caractères.';

  @override
  String get registerNamesRequired => 'Entrez votre nom et un nom de famille.';

  @override
  String get registerEmailTaken =>
      'Un compte avec cet e-mail existe déjà. Connectez-vous ou utilisez un autre e-mail.';

  @override
  String get authEmailInvalid => 'Saisissez une adresse e-mail valide.';

  @override
  String get authFieldsInvalid =>
      'Certaines informations n’ont pas été acceptées. Vérifiez le formulaire et réessayez.';

  @override
  String get familyMapTooltip => 'Carte familiale';

  @override
  String get alertsTooltip => 'Alertes';

  @override
  String get familyMembersMenu => 'Membres de la famille';

  @override
  String get appearanceMenu => 'Apparence';

  @override
  String get digestPreferencesMenu => 'Préférences du résumé';

  @override
  String get settingsTitle => 'Paramètres';

  @override
  String get settingsGroupLanguage => 'Langue et apparence';

  @override
  String get settingsGroupSecurity => 'Sécurité';

  @override
  String get settingsGroupAccount => 'Compte';

  @override
  String get settingsSignOut => 'Se déconnecter';

  @override
  String get settingsSignOutAll => 'Déconnexion de tous les appareils';

  @override
  String get settingsValueOn => 'Activé';

  @override
  String get settingsValueOff => 'Désactivé';

  @override
  String get settingsSignOutAllTitle =>
      'Se déconnecter de tous les appareils ?';

  @override
  String get settingsSignOutAllBody =>
      'Vous devrez vous connecter à nouveau sur chaque appareil qui utilise votre compte, y compris celui-ci.';

  @override
  String get settingsSignOutAllConfirm => 'Se déconnecter partout';

  @override
  String get settingsSecurityCardTitle =>
      'Terminer la sécurisation de votre compte';

  @override
  String get settingsSecurityCardLine =>
      'La vérification en deux étapes est désactivée';

  @override
  String get settingsSecurityCardButton => 'Activer';

  @override
  String get settingsTimeZone => 'Fuseau horaire';

  @override
  String get signOutTooltip => 'Se déconnecter';

  @override
  String get familyLoadFailed =>
      'Impossible de charger votre famille. Vérifiez votre connexion et réessayez.';

  @override
  String get noChildrenYet =>
      'Pas encore d’enfants — appuyez sur « Ajouter un enfant »';

  @override
  String get addChild => 'Ajouter un enfant';

  @override
  String get statusOnline => 'en ligne';

  @override
  String get statusOffline => 'hors ligne';

  @override
  String get noLocationYet => 'Aucune position pour le moment';

  @override
  String childLocationAtPlace(String place) {
    return 'À $place';
  }

  @override
  String childLocationNearPlace(String place) {
    return 'Près de $place';
  }

  @override
  String get screenTime => 'Temps d’écran';

  @override
  String screenTimeValue(int minutes, int limit) {
    String _temp0 = intl.Intl.pluralLogic(
      limit,
      locale: localeName,
      other: '$limit min',
      zero: '— min',
    );
    return '$minutes / $_temp0';
  }

  @override
  String liveActivityToday(String app, int minutes) {
    return '$app · $minutes min aujourd’hui';
  }

  @override
  String wellbeingScore(int score) {
    return 'Bien-être $score/100';
  }

  @override
  String get wellbeingUsage => 'utilisation';

  @override
  String get wellbeingSocial => 'social';

  @override
  String get wellbeingSafety => 'sécurité';

  @override
  String get paused => 'En pause';

  @override
  String get internet => 'Internet';

  @override
  String get internetPausing => 'Suspension d’Internet en cours…';

  @override
  String get internetResuming => 'Rétablissement d’Internet en cours…';

  @override
  String get internetPauseConfirmed => 'Internet suspendu';

  @override
  String get internetResumeConfirmed => 'Internet rétabli';

  @override
  String get internetPausePartial => 'Internet suspendu sur certains appareils';

  @override
  String get internetResumePartial => 'Internet rétabli sur certains appareils';

  @override
  String get internetPauseUnconfirmed => 'Suspension non confirmée';

  @override
  String get internetResumeUnconfirmed => 'Rétablissement non confirmé';

  @override
  String get internetConfirmAll => 'Tous les appareils ont confirmé';

  @override
  String internetConfirmCount(int done, int total) {
    return 'Appareils ayant confirmé : $done sur $total';
  }

  @override
  String internetExcluded(String device) {
    return '$device ne fait pas partie de la demande';
  }

  @override
  String internetUnavailable(String device) {
    return '$device n’a pas encore confirmé';
  }

  @override
  String internetWaitingOn(String device) {
    return 'En attente de confirmation de $device';
  }

  @override
  String internetNotConfirmed(String device) {
    return '$device n’a pas confirmé';
  }

  @override
  String pauseInternetTitle(String name) {
    return 'Suspendre l’accès à Internet pour $name ?';
  }

  @override
  String resumeInternetTitle(String name) {
    return 'Rétablir l’accès à Internet pour $name ?';
  }

  @override
  String get pauseInternetBody =>
      'Les sites web et les applications qui ont besoin d’Internet ne fonctionnent plus jusqu’à la reprise. Sur les téléphones et les tablettes, les applications de votre liste « Toujours autorisé » restent accessibles. Sur iPhone et iPad, toutes les autres applications, sauf Téléphone, se ferment aussi.';

  @override
  String get internetRetryPause =>
      'Renvoyer la demande de pause à tous les appareils';

  @override
  String get internetRetryResume =>
      'Renvoyer la demande de reprise à tous les appareils';

  @override
  String get internetRetryPauseSentence =>
      'Renvoyer la demande de pause à tous les appareils.';

  @override
  String get internetRetryResumeSentence =>
      'Renvoyer la demande de reprise à tous les appareils.';

  @override
  String get resumeInternetBody =>
      'Les règles définies pour les applications et les sites restent en vigueur.';

  @override
  String get pause => 'Mettre en pause';

  @override
  String get resume => 'Reprendre';

  @override
  String get internetChangeFailed =>
      'Impossible de changer l’accès à Internet. Vérifiez votre connexion et réessayez.';

  @override
  String get parentalConsent => 'Consentement parental';

  @override
  String get childDetails => 'Détails de l’enfant';

  @override
  String get consentNotice =>
      'Avant d’ajouter un enfant, nous devons confirmer que vous êtes son parent ou son représentant légal.';

  @override
  String get consentMethodLabel => 'Mode de vérification du consentement';

  @override
  String get jurisdictionLabel => 'Où vit votre famille ?';

  @override
  String get childNameLabel => 'Nom de l’enfant';

  @override
  String get birthDateLabel => 'Date de naissance';

  @override
  String get birthDateHelp => 'Les règles d’âge d’OSRA utilisent cette date.';

  @override
  String get birthDateRequired =>
      'Choisissez la date de naissance de votre enfant. OSRA est destinée aux enfants de moins de 18 ans.';

  @override
  String get birthDateMissing => 'Date de naissance manquante';

  @override
  String get childFallback => 'Enfant';

  @override
  String get tabOverview => 'Aperçu général';

  @override
  String get tabApps => 'Apps';

  @override
  String get tabSocial => 'Social';

  @override
  String get tabLocation => 'Position';

  @override
  String get tabAlerts => 'Alertes';

  @override
  String get reportsTooltip => 'Rapports';

  @override
  String get searchSafetyTooltip => 'Recherche & sécurité web';

  @override
  String get editRules => 'Modifier les règles';

  @override
  String bornOn(String date) {
    return 'Date de naissance : $date';
  }

  @override
  String get socialMonitoringTitle => 'Suivi social';

  @override
  String get devices => 'Appareils';

  @override
  String get pairADevice => 'Associer un appareil';

  @override
  String get noDevicesRegistered => 'Aucun appareil enregistré';

  @override
  String get renameDevice => 'Renommer l\'appareil';

  @override
  String get renameDeviceTitle => 'Renommer l\'appareil';

  @override
  String get deviceNameLabel => 'Nom de l\'appareil';

  @override
  String get deviceNameHint => 'ex. Téléphone d\'école';

  @override
  String get deviceNameHelper => 'Seuls vous et l\'autre parent voyez ce nom.';

  @override
  String deviceNameUseModel(String model) {
    return 'Utiliser le nom du modèle ($model)';
  }

  @override
  String get deviceNameEmpty => 'Saisissez un nom pour l\'appareil.';

  @override
  String deviceNameTooLong(int max) {
    return 'Utilisez au maximum $max caractères.';
  }

  @override
  String get renameDeviceSuccess => 'Appareil renommé';

  @override
  String get renameDeviceFailed =>
      'Impossible de renommer l\'appareil. Vérifiez votre connexion Internet et réessayez.';

  @override
  String get removeDevice => 'Retirer l’appareil';

  @override
  String removeDeviceConfirmTitle(String device) {
    return 'Retirer $device ?';
  }

  @override
  String get removeDeviceConfirmBody =>
      'Ce téléphone ne sera plus protégé. Pour l’utiliser à nouveau, vous devrez l’associer de nouveau.';

  @override
  String removeDeviceSuccess(String device) {
    return '$device a été supprimé.';
  }

  @override
  String get removeDeviceFailed =>
      'Impossible de supprimer l’appareil. Vérifiez votre connexion et réessayez.';

  @override
  String lastSeenLabel(String time) {
    return 'Dernière activité : $time';
  }

  @override
  String get deliveryStatus => 'État de transmission';

  @override
  String get ring => 'Faire sonner';

  @override
  String get lock => 'Verrouiller';

  @override
  String get unlock => 'Déverrouiller';

  @override
  String get pauseNet => 'Suspendre Internet';

  @override
  String get resumeNet => 'Rétablir Internet';

  @override
  String get checkingCommandDelivery =>
      'Vérification de la transmission des commandes…';

  @override
  String get commandDeliveryUnavailable =>
      'Suivi de transmission des commandes indisponible';

  @override
  String get noCommandsYet => 'Pas encore de commandes';

  @override
  String latestCommand(String type, String status, String time) {
    return 'Dernière : $type · $status · $time';
  }

  @override
  String get bonusTime => 'Temps bonus';

  @override
  String get extraScreenTimeToday =>
      'Temps d’écran supplémentaire aujourd’hui seulement';

  @override
  String bonusGranted(int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: '+$minutes minutes accordées aujourd’hui',
      one: '+1 minute accordée aujourd’hui',
    );
    return '$_temp0';
  }

  @override
  String get bonusFailed =>
      'Impossible d’ajouter du temps bonus. Vérifiez votre connexion et réessayez.';

  @override
  String get windDown => 'Retour au calme';

  @override
  String get windDownBody =>
      'L’appareil affiche un rappel avant le coucher, puis se verrouille.';

  @override
  String get windDownSubtitle => 'Rappel discret, puis l’écran se verrouille';

  @override
  String windDownConfirm(int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: 'L’écran se verrouillera dans $minutes minutes sur l’appareil',
      one: 'L’écran se verrouillera dans 1 minute sur l’appareil',
    );
    return '$_temp0';
  }

  @override
  String get windDownFailed =>
      'Impossible de démarrer le retour au calme. Vérifiez votre connexion et réessayez.';

  @override
  String commandQueued(String command, String device) {
    return '$command en file d’attente pour $device — l’appareil ne l’a pas encore confirmé.';
  }

  @override
  String netQueued(String action, String device) {
    return '$action en file d’attente pour $device — l’appareil ne l’a pas encore confirmé.';
  }

  @override
  String get commandFailed =>
      'Impossible d’envoyer la commande. Vérifiez votre connexion et réessayez.';

  @override
  String commandErrorForbidden(String command, String device) {
    return 'Vous n’avez pas l’autorisation d’envoyer $command à $device. Le propriétaire de la famille peut vous donner accès.';
  }

  @override
  String commandErrorRateLimited(String command, String device) {
    return '$command n’a pas été envoyé à $device : trop de demandes pour le moment. Essayez à nouveau dans une minute.';
  }

  @override
  String commandErrorConsentWithdrawn(String command, String device) {
    return '$command n’a pas été envoyé à $device : cet enfant n’a pas de consentement actif, donc la surveillance est suspendue. Ouvrez Consentement parental sur la page de l’enfant pour voir pourquoi.';
  }

  @override
  String commandErrorJurisdictionMismatch(String command, String device) {
    return '$command n’a pas été envoyé à $device : le consentement de cet enfant a été donné pour une région différente de celle de votre famille ; la surveillance est donc suspendue. Ouvrez Consentement parental sur la page de l’enfant pour plus de détails.';
  }

  @override
  String commandRefusedBackgroundLocation(String command, String device) {
    return '$command n’a pas été envoyé à $device. La localisation n’y est pas réglée sur « Toujours autoriser ». Ouvrez OSRA Kids sur $device et autorisez-la pour que la localisation et les alertes de lieu fonctionnent.';
  }

  @override
  String commandRefusedLocationPermission(String command, String device) {
    return '$command n’a pas été envoyé à $device : l’appareil n’a pas d’autorisation de localisation. Demandez à votre enfant d’ouvrir OSRA Kids et d’accorder l’accès à la localisation.';
  }

  @override
  String get commandRefusedLockScreen =>
      'Le verrouillage ne peut pas rester actif sur l’appareil de votre enfant. Activez le service d’accessibilité d’OSRA Kids sur cet appareil.';

  @override
  String get commandRefusedLockScreenIos =>
      'Ouvrez OSRA Kids sur l’iPhone de votre enfant et autorisez l’accès à « Temps d’écran ».';

  @override
  String get commandRefusedLockScreenUnknownDevice =>
      'Ouvrez OSRA Kids sur l’appareil de votre enfant et terminez les étapes d’autorisation.';

  @override
  String get commandRefusedWebFilter =>
      'Le filtre Web n’est pas configuré sur l’appareil de votre enfant ; l’accès à Internet n’a donc pas été suspendu.';

  @override
  String get commandRefusedWebFilterStart =>
      'La suspension de l’accès à Internet n’a pas pu démarrer sur l’appareil de votre enfant. Ouvrez OSRA Kids sur cet appareil et réessayez.';

  @override
  String get commandRefusedUnsupportedCommand =>
      'Mettez à jour OSRA Kids sur l’appareil de votre enfant pour utiliser cette commande.';

  @override
  String commandRefusedNotSupported(String command, String device) {
    return '$command n’est pas disponible sur $device : cet appareil ou cette version de l’application ne le prend pas en charge ; rien n’a donc été envoyé.';
  }

  @override
  String get commandRefusedInvalidPayload =>
      'L’appareil a rejeté les paramètres de cette commande.';

  @override
  String get rulesBehindHint =>
      'Le téléphone n’a pas encore pris en compte cette modification.';

  @override
  String get rulesWaitingFirstApply =>
      'En attente de l’application des règles par le téléphone.';

  @override
  String get rulesLoadFailed =>
      'Impossible de charger les règles. Vérifiez votre connexion et réessayez.';

  @override
  String get noPerAppRules => 'Pas de règles par application';

  @override
  String get appActionBlock => 'Bloquer';

  @override
  String get appActionTimeLimit => 'Limite de temps';

  @override
  String get appActionAllow => 'Autoriser';

  @override
  String get locationLoadFailed =>
      'Impossible de charger la position. Vérifiez votre connexion et réessayez.';

  @override
  String get noLocationReported => 'Aucune position transmise pour le moment';

  @override
  String accuracyLabel(int meters, String time) {
    return 'Précision ±$meters m · $time';
  }

  @override
  String accuracyShort(int meters) {
    return '±$meters m';
  }

  @override
  String get mapPreview => 'Aperçu de la carte';

  @override
  String get mapLoadFailed => 'Impossible de charger la carte.';

  @override
  String get locationHistoryLoadFailed =>
      'Impossible de charger l’historique de localisation. Vérifiez votre connexion et réessayez.';

  @override
  String get noLocationHistoryToday =>
      'Pas d’historique de localisation pour aujourd’hui';

  @override
  String get todaysRoute => 'Trajet du jour';

  @override
  String get back15Tooltip => 'Reculer de 15 min';

  @override
  String get forward15Tooltip => 'Avancer de 15 min';

  @override
  String get accuracyUnknown => 'Précision inconnue';

  @override
  String get readPermissionRequired =>
      'Le propriétaire de votre famille peut vous donner accès à cela.';

  @override
  String get readErrorConsentMissing =>
      'Cette modification n’a pas été enregistrée : cet enfant n’a pas de consentement actif, donc la surveillance est suspendue. Ouvrez le consentement parental sur la page de l’enfant pour voir pourquoi.';

  @override
  String get readErrorConsentRegion =>
      'Cette modification n’a pas été enregistrée : le consentement de cet enfant a été donné pour une région différente de celle de votre famille. Ouvrez Consentement parental sur la page de l’enfant pour plus de détails.';

  @override
  String addChildConsentRegion(String region) {
    return 'La région de consentement doit correspondre à la région de votre famille ($region). Choisissez $region et réessayez.';
  }

  @override
  String get p04WhatWeCollect => 'Ce que nous collectons';

  @override
  String get p04GuardianConfirm =>
      'Je suis le parent ou le tuteur légal de cet enfant.';

  @override
  String get p04GuardianRequired =>
      'Cochez la case pour confirmer que vous êtes le parent ou le tuteur de cet enfant.';

  @override
  String get editBirthDateTitle => 'Corriger la date de naissance';

  @override
  String get editBirthDateNote =>
      'Les règles d’âge d’OSRA utilisent cette date : la modifier peut activer ou désactiver des fonctions. OSRA garde une trace de la modification.';

  @override
  String editBirthDateLocked(String email) {
    return 'Cette date de naissance ne peut pas être modifiée ici. Écrivez à $email pour obtenir de l’aide.';
  }

  @override
  String get editBirthDateWouldEnd =>
      'Cette date mettrait fin à OSRA pour cet enfant ; elle n’a donc pas été enregistrée. Vérifiez la date. Seul le propriétaire de la famille peut la confirmer.';

  @override
  String get endOsraTitle => 'Cette date est-elle correcte ?';

  @override
  String endOsraBody(String date, String child) {
    return 'Avec la date de naissance $date, OSRA prend fin pour $child. Les règles, le verrouillage, la position, les alertes et le SOS s’arrêtent tous. Vous ne pourrez pas rétablir l’ancienne date dans l’application.';
  }

  @override
  String get endOsraZoneTitle => 'Ce fuseau horaire est-il correct ?';

  @override
  String endOsraZoneBody(String zone, String children) {
    return 'Avec le fuseau horaire $zone, OSRA prend fin pour $children. Les règles, le verrouillage, la position, les alertes et le SOS s’arrêtent tous.';
  }

  @override
  String endOsraConfirmChild(String child) {
    return 'Mettre fin à OSRA pour $child';
  }

  @override
  String get endOsraConfirmChildren => 'Mettre fin à OSRA pour ces enfants';

  @override
  String get alertTitleTimeZoneCheck =>
      'Vérifiez le fuseau horaire de la famille';

  @override
  String get alertTitleProtectionOnAgain =>
      'La protection OSRA est de nouveau active';

  @override
  String alertBodyProtectionOnAgain(String child) {
    return 'Le fuseau horaire de la famille a été modifié et OSRA fonctionne de nouveau pour $child. Vérifiez que chaque appareil est protégé.';
  }

  @override
  String get awaitingRestartIphone =>
      'OSRA ne protège pas encore cet iPhone. Ouvrez-y OSRA Kids et autorisez de nouveau Temps d’écran.';

  @override
  String get awaitingRestartDevice =>
      'OSRA ne protège pas encore cet appareil. Ouvrez-y OSRA Kids et vérifiez qu’il est connecté à Internet.';

  @override
  String alertBodyTimeZoneCheckOwner(String zone, String child) {
    return 'Avec le fuseau horaire $zone, OSRA s’est arrêté pour $child. Ce fuseau horaire est-il correct ? Ouvrez l’application OSRA pour répondre.';
  }

  @override
  String alertBodyTimeZoneCheck(String child) {
    return 'Avec le fuseau horaire de la famille, OSRA s’est arrêté pour $child. Le propriétaire de la famille est invité à le vérifier.';
  }

  @override
  String alertBodyTimeZoneEnded(String child) {
    return 'Avec le fuseau horaire de la famille, OSRA prend fin pour $child. Les règles, le verrouillage, la position, les alertes et le SOS ne fonctionnent plus sur les appareils de $child.';
  }

  @override
  String get endOsraOthersTold => 'Les autres parents sont prévenus.';

  @override
  String get endOsraConfirm => 'Mettre fin à OSRA pour cet enfant';

  @override
  String get goBack => 'Retour';

  @override
  String get alertTitleProtectionEnded => 'La protection OSRA a pris fin';

  @override
  String alertBodyProtectionEnded(String who, String child) {
    return '$who a confirmé une date de naissance qui met fin à OSRA pour $child. Les règles, le verrouillage, la position, les alertes et le SOS ne fonctionnent plus sur les appareils de $child.';
  }

  @override
  String alertTitleConsentWithdrawn(String child) {
    return 'OSRA s’est arrêté pour $child';
  }

  @override
  String alertBodyConsentWithdrawn(String who, String child) {
    return '$who a retiré le consentement pour $child. Le SOS, les alertes, la position, les règles et le verrouillage cessent de fonctionner sur les appareils de $child. OSRA ne collecte plus de nouvelles données sur $child. Cela ne supprime pas les données déjà collectées. $who peut redonner le consentement dans l’application OSRA, et OSRA reprendra.';
  }

  @override
  String alertBodyConsentWithdrawnNoName(String child) {
    return 'Le responsable de la famille a retiré le consentement pour $child. Le SOS, les alertes, la position, les règles et le verrouillage cessent de fonctionner sur les appareils de $child. OSRA ne collecte plus de nouvelles données sur $child. Cela ne supprime pas les données déjà collectées. Le responsable de la famille peut redonner le consentement dans l’application OSRA, et OSRA reprendra.';
  }

  @override
  String get p04AddTitle => 'Ajouter un enfant';

  @override
  String get familyDone => 'Terminé';

  @override
  String get familyMembersTitle => 'Membres de la famille';

  @override
  String get familyParentsHeading => 'Parents';

  @override
  String get familyNoParents => 'Aucun parent trouvé';

  @override
  String get familyInviteMember => 'Inviter un membre';

  @override
  String get familyPendingInvites => 'Invitations en attente';

  @override
  String get familyInvitesLoadFailed =>
      'Impossible de charger les invitations. Vérifiez votre connexion et réessayez.';

  @override
  String get familyNoPendingInvites => 'Aucune invitation en attente';

  @override
  String get familyRevokeInvite => 'Révoquer l’invitation';

  @override
  String familyInviteRevoked(String email) {
    return 'Invitation envoyée à $email révoquée';
  }

  @override
  String get familyRevokeFailed =>
      'Impossible de révoquer l’invitation. Vérifiez votre connexion et réessayez.';

  @override
  String get familyEnterEmail => 'Saisissez une adresse e-mail';

  @override
  String get familyInviteSent => 'Invitation envoyée';

  @override
  String get familyEmailLabel => 'Adresse électronique';

  @override
  String get familyRoleLabel => 'Rôle';

  @override
  String get familyRoleCoParent => 'Coparent';

  @override
  String get familyRoleGuardian => 'Tuteur';

  @override
  String get familyPermissions => 'Autorisations';

  @override
  String get listSeparator => ', ';

  @override
  String familyInviteSentTo(String email) {
    return 'Invitation envoyée à $email.';
  }

  @override
  String get familyTokenExplanation =>
      '(version de test : partagez ce jeton — le parent invité s’inscrit, puis envoie une requête POST d’acceptation avec ce jeton)';

  @override
  String get familySendInvite => 'Envoyer une invitation';

  @override
  String get familyCopyToken => 'Copier le jeton';

  @override
  String get familyTokenCopied => 'Jeton copié';

  @override
  String get familyPermRules => 'Règles';

  @override
  String get familyPermLocation => 'Localisation';

  @override
  String get familyPermAlerts => 'Alertes';

  @override
  String get familyPermSocial => 'Social';

  @override
  String get familyMapTitle => 'Carte familiale';

  @override
  String get familyMapAddGeofence => 'Ajouter un lieu';

  @override
  String familyMapLastUpdate(String time) {
    return 'Dernière mise à jour : $time';
  }

  @override
  String get familyMapLastUpdateUnknown => 'inconnue';

  @override
  String familyMapBattery(int pct) {
    return 'Batterie : $pct %';
  }

  @override
  String get familyMapRing => 'Faire sonner le téléphone';

  @override
  String get familyMapLock => 'Verrouiller l’appareil';

  @override
  String familyMapRingQueued(String model) {
    return 'Sonnerie en file d’attente pour $model — l’appareil ne l’a pas encore confirmé.';
  }

  @override
  String familyMapLockQueued(String model) {
    return 'Verrouillage en file d’attente pour $model — l’appareil ne l’a pas encore confirmé.';
  }

  @override
  String get familyMapCommandFailed =>
      'Impossible d’envoyer la commande. Vérifiez votre connexion et réessayez.';

  @override
  String get familyMapNoChildren => 'Aucun enfant à afficher';

  @override
  String get familyMapEnterLabel => 'Saisissez un libellé';

  @override
  String familyMapGeofenceAdded(String name) {
    return 'Lieu « $name » ajouté';
  }

  @override
  String get familyMapChild => 'Enfant';

  @override
  String get familyMapLabelField => 'Libellé (p. ex. École)';

  @override
  String familyMapRadius(int meters) {
    return 'Rayon : $meters m';
  }

  @override
  String familyMapMeters(int meters) {
    return '$meters m';
  }

  @override
  String get familyMapCreate => 'Créer';

  @override
  String get alertsLoadFailed =>
      'Impossible de charger les alertes. Vérifiez votre connexion et réessayez.';

  @override
  String get noRecentAlerts => 'Aucune alerte récente';

  @override
  String get acknowledgeTooltip => 'Marquer comme lu';

  @override
  String ageRating(String rating) {
    return 'Classification par âge : $rating';
  }

  @override
  String get risks => 'Risques';

  @override
  String get saferAlternatives => 'Des alternatives plus sûres';

  @override
  String get noInsightsYet =>
      'Pas encore d’informations pour cette application';

  @override
  String get insightsLoadFailed =>
      'Impossible de charger les informations de l’application. Vérifiez votre connexion et réessayez.';

  @override
  String get commandLock => 'Verrouiller';

  @override
  String get commandUnlock => 'Déverrouiller';

  @override
  String get commandRing => 'Faire sonner';

  @override
  String get commandStopRing => 'Arrêter la sonnerie';

  @override
  String get commandClearSos => 'Annuler l’alerte SOS';

  @override
  String get commandPauseDevice => 'Mettre l’appareil en pause';

  @override
  String get commandResumeDevice => 'Réactiver l’appareil';

  @override
  String get commandPausingDevice => 'Mise en pause…';

  @override
  String get commandResumingDevice => 'Reprise...';

  @override
  String get commandPauseInternet => 'Suspendre l’accès à Internet';

  @override
  String get commandResumeInternet => 'Rétablir l’accès à Internet';

  @override
  String get scopeThisDevice => 'Cet appareil';

  @override
  String get scopeAllDevices => 'Tous les appareils associés';

  @override
  String get deviceControlPending => 'En attente de cet appareil';

  @override
  String get deviceControlFailed =>
      'Cet appareil n’a pas pu appliquer la modification';

  @override
  String get commandBonusTime => 'Temps bonus';

  @override
  String get commandWindDown => 'Retour au calme';

  @override
  String get commandLocateNow => 'Localiser maintenant';

  @override
  String get commandRulesUpdated => 'Mise à jour des règles';

  @override
  String get commandConsentGranted => 'Consentement accordé';

  @override
  String get commandConsentRevoked => 'Consentement retiré';

  @override
  String get statusConfirmed => 'Confirmé par l’appareil';

  @override
  String get statusDelivered =>
      'Transmis — en attente de confirmation de l’appareil';

  @override
  String get statusFailed => 'Non exécuté sur l’appareil';

  @override
  String get statusExpired => 'Expiré avant transmission';

  @override
  String get statusPending => 'En cours — en attente de l’appareil';

  @override
  String get alertsTitle => 'Alertes';

  @override
  String get noAlertsYet => 'Pas encore d’alertes';

  @override
  String get alertsMarkAllRead => 'Marquer tout comme lu';

  @override
  String alertsMarkAllReadFor(String name) {
    return 'Tout marquer comme lu pour $name';
  }

  @override
  String get alertsDismissAll => 'Tout ignorer';

  @override
  String alertsDismissAllFor(String name) {
    return 'Tout ignorer pour $name';
  }

  @override
  String alertsMarkedRead(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count alertes marquées comme lues',
      one: '1 alerte marquée comme lue',
      zero: 'Aucune alerte marquée comme lue',
    );
    return '$_temp0';
  }

  @override
  String alertsDismissed(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count alertes ignorées',
      one: '1 alerte ignorée',
      zero: 'Aucune alerte ignorée',
    );
    return '$_temp0';
  }

  @override
  String get loadMore => 'Charger plus';

  @override
  String get acknowledgeFailed =>
      'Impossible d’ignorer l’alerte. Vérifiez votre connexion et réessayez.';

  @override
  String categoryLabel(String category) {
    return 'Catégorie: $category';
  }

  @override
  String severityLabel(String severity) {
    return 'Gravité : $severity';
  }

  @override
  String timeLabel(String time) {
    return 'Heure: $time';
  }

  @override
  String get allowAction => 'Autoriser';

  @override
  String get blockThisApp => 'Bloquer cette application';

  @override
  String get appBlockedSnack => 'App bloquée';

  @override
  String get blockFailed =>
      'Impossible de bloquer l’application. Vérifiez votre connexion et réessayez.';

  @override
  String get severityCritical => 'Critique';

  @override
  String get severityWarning => 'Avertissement';

  @override
  String get severityInfo => 'Info';

  @override
  String get alertCategoryWebThreat => 'Site bloqué';

  @override
  String get alertCategoryAppBlocked => 'Application bloquée';

  @override
  String get alertCategoryScreenTime => 'Temps d’écran';

  @override
  String get alertCategoryGeofence => 'Lieux';

  @override
  String get alertCategorySos => 'SOS';

  @override
  String get alertCategoryAiConcern => 'Contenu préoccupant';

  @override
  String get alertCategoryCyberbullying => 'Harcèlement';

  @override
  String get alertCategorySelfHarm => 'Automutilation';

  @override
  String get alertCategoryGrooming => 'Sollicitation à des fins sexuelles';

  @override
  String get alertCategoryTamper => 'Protection';

  @override
  String get alertCategoryVpnDetected => 'VPN';

  @override
  String get alertCategoryInstallRequest => 'Nouvelle application installée';

  @override
  String get alertCategoryUnknownContact => 'Contact inconnu';

  @override
  String get tabScreenTime => 'Temps d’écran';

  @override
  String get tabWebFilter => 'Filtre Web';

  @override
  String get tabRoutines => 'Routines';

  @override
  String dailyLimit(int minutes) {
    return 'Limite quotidienne : $minutes min';
  }

  @override
  String weekendLimit(int minutes) {
    return 'Limite du week-end: $minutes min';
  }

  @override
  String get bedtime => 'Heure du coucher';

  @override
  String get starts => 'Début';

  @override
  String get ends => 'Fin';

  @override
  String get schoolHours => 'Heures d’école';

  @override
  String blockedNowBy(String reason, String time) {
    return 'Bloqué maintenant par $reason (jusqu’à $time)';
  }

  @override
  String get weekdayMon => 'Lun';

  @override
  String get weekdayTue => 'Mar';

  @override
  String get weekdayWed => 'Mer';

  @override
  String get weekdayThu => 'Jeu';

  @override
  String get weekdayFri => 'Ven';

  @override
  String get weekdaySat => 'Sam';

  @override
  String get weekdaySun => 'Dim';

  @override
  String get recommendedProtection => 'Protection recommandée';

  @override
  String get recommendedProtectionSubtitle =>
      'Bloquer les 13 catégories recommandées';

  @override
  String get disablingRecommended =>
      'La désactivation des catégories recommandées réduit la protection. Continuer?';

  @override
  String get blockedCategories => 'Catégories bloquées';

  @override
  String get categoryPornography => 'Pornographie';

  @override
  String get categoryGambling => 'Jeux d’argent';

  @override
  String get categoryDrugs => 'Drogues';

  @override
  String get categoryViolence => 'Violence';

  @override
  String get categoryWeapons => 'Armes';

  @override
  String get categoryHate => 'Discours de haine';

  @override
  String get categorySelfHarm => 'Automutilation';

  @override
  String get categoryDating => 'Rencontres';

  @override
  String get categorySocialMediaNsfw => 'Réseaux sociaux pour adultes';

  @override
  String get categoryChatRandom => 'Discussion aléatoire';

  @override
  String get categoryProxiesVpn => 'Proxys et VPN';

  @override
  String get categoryWarez => 'Piratage';

  @override
  String get categoryAiChatbots => 'Chatbots IA';

  @override
  String get categoryLgbt => 'LGBT';

  @override
  String get categorySocialMedia => 'Réseaux sociaux';

  @override
  String get categoryChat => 'Chat';

  @override
  String get allowedDomainsLabel =>
      'Domaines autorisés (séparés par des virgules)';

  @override
  String get blockedDomainsLabel =>
      'Domaines bloqués (séparés par des virgules)';

  @override
  String get enforceSafeSearch => 'Appliquer SafeSearch';

  @override
  String get youtubeRestrictedMode => 'Mode restreint YouTube';

  @override
  String get youtubeRestrictedDesc =>
      'Masque la plupart des vidéos pour adultes. Le filtre de YouTube en laisse passer certaines : pour plus de sécurité, bloquez YouTube ou fixez une limite d’utilisation dans Applications.';

  @override
  String get strict => 'Strict';

  @override
  String get moderate => 'Modéré';

  @override
  String get off => 'Désactivé';

  @override
  String get alwaysAllowed => 'Toujours autorisé';

  @override
  String get alwaysAllowedDesc =>
      'Ces applications restent accessibles pendant l’heure du coucher, les heures d’école, les pauses et les routines.';

  @override
  String get addPaymentApp => 'Ajouter une application de paiement';

  @override
  String get bedtimeBlocksPayments =>
      'L’heure du coucher bloque aussi les applications de paiement comme Samsung Pay ou Google Wallet. Si votre famille en a besoin la nuit, ajoutez-la à « Toujours autorisé » ci-dessous.';

  @override
  String get noAlwaysAllowedApps =>
      'Aucune application toujours autorisée pour le moment';

  @override
  String get addApp => 'Ajouter une application';

  @override
  String get addAppRule => 'Ajouter une règle d’application';

  @override
  String get chooseInstalledApp => 'Choisir parmi les applications de l’enfant';

  @override
  String get installedAppsTitle => 'Applications installées';

  @override
  String get searchApps => 'Rechercher des applications';

  @override
  String get showSystemApps => 'Afficher les applications système';

  @override
  String get alreadyRuled => 'Règle déjà définie';

  @override
  String get essentialAppRow =>
      'Toujours autorisé (nécessaire pour les appels et la sécurité)';

  @override
  String get installedAppsEmpty =>
      'Aucune application transmise pour le moment';

  @override
  String get installedAppsEmptyHint =>
      'La liste apparaîtra après la prochaine synchronisation de l’appareil enfant (jusqu’à 15 minutes).';

  @override
  String get appInfoOffTitle => 'Applications et temps d’écran non reçus';

  @override
  String get appInfoOffBody =>
      'Le téléphone de votre enfant ne les envoie pas. Pour les activer, ouvrez OSRA Kids sur ce téléphone et terminez la configuration. Vous avez besoin du code parental. Les règles que vous avez définies fonctionnent toujours.';

  @override
  String get appInfoOffOlderList =>
      'Les applications affichées ici proviennent du dernier envoi de la liste ; elle n’est peut-être plus à jour.';

  @override
  String get appPickerIosEmptyTitle => 'Aucune app choisie pour le moment';

  @override
  String appPickerIosEmptyBody(Object child) {
    return 'Ouvrez OSRA Kids sur l’iPhone de $child et choisissez les applications que vous souhaitez gérer. Elles apparaîtront ici.';
  }

  @override
  String get installedAppsNoMatch =>
      'Aucune app ne correspond à votre recherche.';

  @override
  String get installedAppsLoadFailed =>
      'Impossible de charger les applications installées. Vérifiez votre connexion et réessayez.';

  @override
  String get appNoLongerInstalled => 'L’application n’est plus installée';

  @override
  String get appNoLongerInstalledRemove =>
      'L’application n’est plus installée. Supprimer';

  @override
  String get appNamePending => 'Nom pas encore disponible';

  @override
  String get appNamePendingRemove => 'Nom pas encore disponible. Supprimer';

  @override
  String installedAppsTruncated(int count) {
    return 'Affichage des $count premières applications.';
  }

  @override
  String get addAlwaysAllowedTitle =>
      'Ajouter une application toujours autorisée';

  @override
  String get appNameLabel => 'Nom de l’application';

  @override
  String get packageIdLabel =>
      'Identifiant du package (par ex. com.example.app)';

  @override
  String get limitPerDayLabel => 'Limite (minutes/jour)';

  @override
  String get addRoutine => 'Ajouter une routine';

  @override
  String get editRoutine => 'Modifier la routine';

  @override
  String get nameLabel => 'Nom';

  @override
  String startTimeButton(String time) {
    return 'Début $time';
  }

  @override
  String endTimeButton(String time) {
    return 'Fin $time';
  }

  @override
  String get blockedAppsLabel =>
      'Applications bloquées (séparées par des virgules)';

  @override
  String get allowedAppsLabel =>
      'Applications autorisées (séparées par des virgules)';

  @override
  String get rulesSaved => 'Règles sauvegardées';

  @override
  String get reportsTitle => 'Rapports';

  @override
  String get screenTimeWebHistoryTooltip => 'Temps d’écran et historique Web';

  @override
  String get sevenDays => '7 jours';

  @override
  String get thirtyDays => '30 jours';

  @override
  String get reportLoadFailed =>
      'Impossible de charger le rapport. Vérifiez votre connexion et réessayez.';

  @override
  String noActivityDays(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: 'Aucune activité enregistrée au cours des $days derniers jours',
      one: 'Aucune activité enregistrée au cours de la dernière journée',
    );
    return '$_temp0';
  }

  @override
  String get appUsage => 'Utilisation des applications';

  @override
  String totalAverage(int total, int avg) {
    return '$total min au total · $avg min/jour en moyenne';
  }

  @override
  String chartLegendRow(String app, int minutes) {
    return '$app: $minutes min';
  }

  @override
  String get noAppUsage => 'Aucune utilisation d’application enregistrée';

  @override
  String get noPerAppBreakdown =>
      'L’utilisation par application est indisponible';

  @override
  String get webSection => 'Web';

  @override
  String urlVisits(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count visites',
      one: '1 visite',
      zero: 'Aucune visite',
    );
    return '$_temp0';
  }

  @override
  String get noBlockedDomains => 'Aucun domaine bloqué';

  @override
  String blockedTimes(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'bloqué $count fois',
      one: 'bloqué 1 fois',
    );
    return '$_temp0';
  }

  @override
  String get safeSearchForced =>
      'SafeSearch est imposé pour la recherche YouTube';

  @override
  String get restrictedModeNote =>
      'Le mode restreint nécessite une inspection HTTPS sur le PC enfant (voir guide)';

  @override
  String get socialAndCommunication => 'Réseaux sociaux et communication';

  @override
  String socialConcerns(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count messages préoccupants',
      one: '1 message préoccupant',
      zero: 'Aucun message préoccupant',
    );
    return '$_temp0';
  }

  @override
  String callsCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count appels',
      one: '1 appel',
      zero: 'Aucun appel',
    );
    return '$_temp0';
  }

  @override
  String smsCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count SMS',
      one: '1 SMS',
      zero: 'Aucun SMS',
    );
    return '$_temp0';
  }

  @override
  String get screenTimeWebTitle => 'Temps d’écran & web';

  @override
  String daysShort(int days) {
    return '$days j';
  }

  @override
  String get couldNotLoadScreenTime =>
      'Impossible de charger le temps d’écran. Vérifiez votre connexion et réessayez.';

  @override
  String noScreenTimeData(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: 'Aucune donnée de temps d’écran au cours des $days derniers jours',
      one: 'Aucune donnée de temps d’écran au cours de la dernière journée',
    );
    return '$_temp0';
  }

  @override
  String noScreenTimeRecorded(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: 'Aucun temps d’écran enregistré au cours des $days derniers jours',
      one: 'Aucun temps d’écran enregistré au cours de la dernière journée',
    );
    return '$_temp0';
  }

  @override
  String totalOverDays(int total, int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count jours',
      one: '1 jour',
    );
    return '$total min au total sur $_temp0';
  }

  @override
  String fewerDaysReturned(int returned, int requested) {
    return 'Seuls $returned des $requested jours demandés ont été reçus ; ils sont affichés tels quels.';
  }

  @override
  String get dayByDay => 'Jour par jour';

  @override
  String get browsingHistory => 'Historique de navigation';

  @override
  String get blockedOnly => 'Bloqué uniquement';

  @override
  String get showLabel => 'Afficher';

  @override
  String get couldNotLoadBrowsing =>
      'Impossible de charger l’historique de navigation. Vérifiez votre connexion et réessayez.';

  @override
  String noBlockedSites(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: 'Aucun site bloqué au cours des $days derniers jours',
      one: 'Aucun site bloqué au cours de la dernière journée',
    );
    return '$_temp0';
  }

  @override
  String noBrowsingHistory(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: 'Aucun historique au cours des $days derniers jours',
      one: 'Aucun historique au cours de la dernière journée',
    );
    return '$_temp0';
  }

  @override
  String showingLatestVisits(int limit) {
    return 'Affichage des $limit dernières visites — augmentez la limite pour en voir plus.';
  }

  @override
  String get blocked => 'Bloqué';

  @override
  String get allowed => 'Autorisé';

  @override
  String dayTooltip(String date, int minutes) {
    return '$date: $minutes min';
  }

  @override
  String get scanQr => 'Scannez ce code QR avec l’app OSRA Kids.';

  @override
  String get typeSixDigit =>
      'Si l’appareil photo ne peut pas le scanner, tapez le code à 6 chiffres ci-dessous sur l’appareil enfant.';

  @override
  String get codeExpired => 'Code expiré';

  @override
  String get generateNewCode =>
      'Générez un nouveau code pour poursuivre l’association.';

  @override
  String pairingQrSemantics(String code) {
    return 'Code QR d’association pour $code';
  }

  @override
  String expiresIn(String time) {
    return 'Expire dans $time';
  }

  @override
  String get regenerate => 'Régénérer';

  @override
  String get copyCode => 'Copier le code';

  @override
  String get codeCopied => 'Code copié';

  @override
  String codeWorksOnce(int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: 'Le code est à usage unique et expire dans $minutes minutes.',
      one: 'Le code est à usage unique et expire dans 1 minute.',
    );
    return '$_temp0';
  }

  @override
  String get pairCodeError =>
      'Le serveur n’a pas renvoyé de code d’association utilisable. Essayez « Régénérer ».';

  @override
  String get pairCreateError =>
      'Impossible de créer un code d’association. Vérifiez la connexion et réessayez.';

  @override
  String get pairConsentError =>
      'Le serveur a besoin du consentement parental pour cet enfant avant de pouvoir créer un code d’association. Revenez en arrière et ajoutez l’enfant à nouveau, puis réessayez.';

  @override
  String get pairClaimTitle => 'Un appareil demande à rejoindre votre famille';

  @override
  String pairClaimBody(String device) {
    return '$device demande à être associé. Autorisez-le uniquement s’il s’agit de l’appareil devant vous.';
  }

  @override
  String get pairClaimDeny => 'Refuser';

  @override
  String get pairClaimAllowed =>
      'Autorisé. Le téléphone termine l’association…';

  @override
  String pairClaimPaired(String device) {
    return '$device est associé.';
  }

  @override
  String get pairClaimDenied =>
      'Refusé. Générez un nouveau code pour associer un téléphone.';

  @override
  String get pairClaimError => 'L’opération a échoué. Réessayez.';

  @override
  String get pairClaimDataCleared =>
      'Les données d’OSRA Kids ont été effacées sur ce téléphone, qui a donc perdu sa protection. Autorisez-le uniquement si vous vous y attendiez.';

  @override
  String get appearanceTitle => 'Apparence';

  @override
  String get themeLabel => 'Thème';

  @override
  String get appearanceDesc =>
      '« Système » suit le réglage de cet appareil. « Clair » ou « Sombre » le remplace uniquement pour OSRA.';

  @override
  String followingDevice(String mode) {
    return 'Suit le réglage de l’appareil (actuellement $mode).';
  }

  @override
  String get lightAlwaysOn => 'Le thème clair est toujours activé.';

  @override
  String get darkAlwaysOn => 'Le thème sombre est toujours activé.';

  @override
  String get languageLabel => 'Langue';

  @override
  String get languageDesc =>
      '« Système » suit le réglage de cet appareil. Choisissez une langue pour la changer uniquement dans OSRA.';

  @override
  String followingLanguage(String language) {
    return 'Suit le réglage de l’appareil (actuellement $language).';
  }

  @override
  String get englishAlwaysOn => 'L’anglais est toujours activé.';

  @override
  String get arabicAlwaysOn => 'L’arabe est toujours activé.';

  @override
  String get monitoring => 'Suivi';

  @override
  String get monitoringSaved => 'Suivi enregistré';

  @override
  String get saveFailed =>
      'Impossible d’enregistrer les modifications. Vérifiez votre connexion et réessayez.';

  @override
  String get saveFailedServer =>
      'Impossible d’enregistrer vos modifications. Elles sont toujours là — réessayez.';

  @override
  String unsentChildPause(String child) {
    return 'Impossible de suspendre l’accès à Internet pour $child.';
  }

  @override
  String unsentChildResume(String child) {
    return 'Impossible de rétablir l’accès à Internet pour $child.';
  }

  @override
  String unsavedChildChange(String child) {
    return 'Impossible d’enregistrer votre modification pour $child.';
  }

  @override
  String get unsavedChildChangeOpen => 'Ouvrir';

  @override
  String get saveMonitoring => 'Enregistrer le suivi';

  @override
  String get concerns => 'Préoccupations';

  @override
  String get flagVoteQuestion => 'OSRA a-t-il eu raison de signaler cela ?';

  @override
  String get flagVoteConcerning => 'Préoccupant';

  @override
  String get flagVoteNotConcerning => 'Non préoccupant';

  @override
  String get flagVoteHelp =>
      'Votre réponse aide OSRA à mieux vérifier les messages.';

  @override
  String get ownerPresenceBody =>
      'Déverrouillez votre téléphone pour enregistrer les modifications des paramètres de votre famille.';

  @override
  String get ownerPresenceCancelled =>
      'Aucune modification n’a été apportée. Confirmez votre identité pour enregistrer.';

  @override
  String get ownerPresenceNoLockTitle =>
      'Définissez d’abord un verrouillage d’écran';

  @override
  String get ownerPresenceNoLockBody =>
      'Pour protéger les paramètres de votre famille, OSRA n’enregistre les modifications qu’après le déverrouillage de ce téléphone. Ajoutez un code PIN, un schéma, une empreinte digitale ou la reconnaissance faciale dans Paramètres, puis revenez ici.';

  @override
  String get flagVoteThanks => 'Merci, noté';

  @override
  String get socialMuteSenderMuted =>
      'Les alertes répétées pour les messages écrits de cet expéditeur sont mises en sourdine.';

  @override
  String get socialMuteTemplateSuppressed =>
      'Les alertes pour les messages similaires de cet expéditeur sont mises en sourdine pendant 7 jours.';

  @override
  String get socialMuteNone =>
      'Merci, votre réponse a été enregistrée. Aucune alerte n’a été mise en sourdine.';

  @override
  String flagVoteBy(String name, String vote) {
    return '$name: $vote';
  }

  @override
  String get flagVoteA11yConcerning => 'Marquer comme préoccupant';

  @override
  String get flagVoteA11yNotConcerning => 'Marquer comme non préoccupant';

  @override
  String get flagVoteClear => 'Effacer le vote';

  @override
  String get flagVoteCleared => 'Vote effacé';

  @override
  String get flagVoteA11yClear => 'Effacer votre vote sur ce message';

  @override
  String get vaultTrustCopy =>
      'Les extraits transitent par une connexion chiffrée et sont stockés sous forme chiffrée sur les serveurs d’OSRA.';

  @override
  String get noConcernsDetected => 'Aucun problème détecté';

  @override
  String get unknownContact => 'Contact inconnu';

  @override
  String get unknownApp => 'App inconnue';

  @override
  String get noPreviewAvailable => 'Aucun aperçu disponible';

  @override
  String get viewInDecryptionVault => 'Voir les détails';

  @override
  String get socialMessage => 'Message de réseau social';

  @override
  String get callsAndTexts => 'Appels & SMS';

  @override
  String get iosNoCallMonitoring =>
      'iOS ne prend pas en charge le suivi des appels téléphoniques ni des SMS.';

  @override
  String get noCallsOrTexts => 'Pas encore d’appels téléphoniques ni de SMS';

  @override
  String get activityLockRow => 'Appareil verrouillé';

  @override
  String activityLockRowDetail(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'L’écran de verrouillage s’est affiché $count fois',
      one: 'L’écran de verrouillage s’est affiché une fois',
      zero: 'L’écran de verrouillage ne s’est pas affiché',
    );
    return '$_temp0';
  }

  @override
  String get unknownNumber => 'Numéro inconnu';

  @override
  String get trustedContacts => 'Contacts de confiance';

  @override
  String get trustedContactsDesc =>
      'Les numéros ajoutés ici ne déclenchent jamais d’alerte sur les messages.';

  @override
  String get phoneNumberLabel => 'Numéro de téléphone';

  @override
  String get saveAllowlist => 'Enregistrer la liste d’autorisation';

  @override
  String get allowlistSaved => 'Liste d’autorisation enregistrée';

  @override
  String get relativeJustNow => 'à l’instant';

  @override
  String relativeMinutesAgo(int count) {
    return 'il y a $count min';
  }

  @override
  String relativeHoursAgo(int count) {
    return 'il y a $count h';
  }

  @override
  String alertChildLabel(String name) {
    return 'Enfant: $name';
  }

  @override
  String relativeOverHoursAgo(int count) {
    return 'il y a plus de $count h';
  }

  @override
  String relativeDaysAgo(int count) {
    return 'il y a $count j';
  }

  @override
  String get decryptedVaultContent => 'Message';

  @override
  String get encryptedFamilyVault => 'Stockage chiffré';

  @override
  String get decryptedContent => 'Extrait';

  @override
  String get copy => 'Copier';

  @override
  String get contentCopied => 'Contenu copié dans le presse-papiers';

  @override
  String get noPreviewContent => 'Aucun contenu de prévisualisation disponible';

  @override
  String get detectedConcernTypes => 'Types de préoccupation détectés';

  @override
  String get commandDeliveryTitle => 'Commandes';

  @override
  String get couldNotLoadChild => 'Impossible de charger cet enfant';

  @override
  String get noDevicesForChild => 'Aucun appareil enregistré pour cet enfant';

  @override
  String get deliveryExplanation =>
      'Une commande n’est confirmée que lorsque l’appareil enfant envoie une confirmation. « Transmis » signifie que l’appareil l’a récupérée, mais n’a pas encore confirmé son exécution.';

  @override
  String get couldNotLoadCommandHistory =>
      'Impossible de charger l’historique des commandes. Vérifiez votre connexion et réessayez.';

  @override
  String createdEvent(String time) {
    return 'Créé $time';
  }

  @override
  String deliveredEvent(String time) {
    return 'Transmis $time';
  }

  @override
  String confirmedEvent(String time) {
    return 'Confirmé $time';
  }

  @override
  String get mfaMenu => 'Vérification en deux étapes';

  @override
  String get mfaSettingsTitle => 'Vérification en deux étapes';

  @override
  String get mfaStatusOn => 'Activée';

  @override
  String get mfaStatusOff => 'Désactivée';

  @override
  String get mfaSettingsStatusOn =>
      'La vérification en deux étapes est activée.';

  @override
  String get mfaSettingsStatusOff =>
      'La vérification en deux étapes est désactivée.';

  @override
  String get mfaSettingsExplanation =>
      'Lorsqu’elle est activée, la connexion nécessite un code de votre application d’authentification en plus de votre mot de passe.';

  @override
  String get mfaSetupAuthenticator => 'Configurer l’authentificateur';

  @override
  String get mfaReplaceAuthenticator => 'Remplacer l’authentificateur';

  @override
  String get mfaRecoveryCodesTitle => 'Codes de récupération';

  @override
  String get mfaRecoveryCodesExplanation =>
      'Dix codes à usage unique. Chacun vous permet de vous connecter une fois si vous perdez votre authentificateur.';

  @override
  String get mfaRegenerateCodes => 'Générer de nouveaux codes de récupération';

  @override
  String get mfaRegenerateWarning =>
      'La génération de nouveaux codes remplace les anciens. Les anciens codes cessent de fonctionner immédiatement.';

  @override
  String get mfaSessionNotice =>
      'Votre session s’est terminée lorsque la vérification en deux étapes a été activée. Connectez-vous à nouveau avec votre nouvel authentificateur.';

  @override
  String get forgotPasswordLink => 'Mot de passe oublié?';

  @override
  String get forgotPasswordTitle => 'Réinitialiser votre mot de passe';

  @override
  String get forgotPasswordIntro =>
      'Entrez l’adresse e-mail associée à votre compte. Nous vous enverrons un lien pour choisir un nouveau mot de passe. Le lien fonctionne pendant 15 minutes.';

  @override
  String get forgotPasswordSubmit => 'Envoyer le lien';

  @override
  String get forgotPasswordSent =>
      'Si un compte utilise cet e-mail, un lien pour choisir un nouveau mot de passe est en route. Vérifiez votre boîte de réception et votre dossier spam.';

  @override
  String get forgotPasswordBackToSignIn => 'Retour à la connexion';

  @override
  String get forgotPasswordEmailRequired => 'Entrez votre email.';

  @override
  String get forgotPasswordInvalidEmail =>
      'Vérifiez l’adresse e-mail et réessayez.';

  @override
  String get forgotPasswordUnavailable =>
      'Nous n’avons pas pu envoyer le lien pour le moment. Essayez à nouveau dans une minute.';

  @override
  String get forgotPasswordNetwork =>
      'Impossible d’atteindre OSRA. Vérifiez votre connexion et réessayez.';

  @override
  String get mfaEnabledOtherDevicesSignedOut =>
      'La vérification en deux étapes est activée. Vos autres appareils ont été déconnectés.';

  @override
  String get mfaReauthTitle => 'Confirmez que c’est vous';

  @override
  String get mfaReauthCode => 'Code d’authentification';

  @override
  String get mfaReauthRequired =>
      'Entrez votre mot de passe ou un code d’authentification actuel.';

  @override
  String get mfaReauthFailed => 'Ce mot de passe ou code n’a pas été accepté.';

  @override
  String get mfaReauthBoth =>
      'Entrez votre mot de passe et un code d’authentification actuel.';

  @override
  String get mfaReauthPasswordExplanation =>
      'Saisissez le mot de passe de votre compte pour créer de nouveaux codes de récupération.';

  @override
  String get mfaReauthPasswordRequired => 'Saisissez votre mot de passe.';

  @override
  String get mfaReauthPasswordFailed => 'Ce mot de passe n’a pas été accepté.';

  @override
  String get mfaEnrollTitle => 'Configurer la vérification en deux étapes';

  @override
  String get mfaEnrollIntro =>
      'Scannez ce code avec une application d’authentification, puis entrez le code à six chiffres qu’elle affiche.';

  @override
  String get mfaEnrollManual =>
      'Impossible de scanner ? Entrez cette clé dans l’application :';

  @override
  String get mfaSecretCopied => 'Clé copiée';

  @override
  String get mfaSecretSemantics => 'Clé de configuration de l’authentificateur';

  @override
  String get mfaEnrollAfterRecovery =>
      'Configurez un nouvel authentificateur pour ce compte. Tant que vous ne le vérifiez pas, la vérification en deux étapes reste désactivée.';

  @override
  String get mfaCodeFieldLabel => 'Code à six chiffres';

  @override
  String get mfaVerify => 'Activer la vérification en deux étapes';

  @override
  String get mfaVerifying => 'Vérification...';

  @override
  String get mfaInvalidCode =>
      'Ce code n’a pas été accepté. Vérifiez l’horloge de votre téléphone et essayez le code suivant.';

  @override
  String get mfaNotEnrolled =>
      'Cette configuration ne fonctionne plus. Recommencez.';

  @override
  String get mfaSessionError =>
      'Votre session est terminée. Connectez-vous à nouveau et réessayez.';

  @override
  String get mfaRecoveryExpired =>
      'Cette session de récupération est terminée. Recommencez la récupération.';

  @override
  String get mfaTooManyAttempts =>
      'Trop de tentatives. Attendez une minute et réessayez.';

  @override
  String get mfaNetworkError =>
      'Impossible d’atteindre OSRA. Vérifiez votre connexion Internet et réessayez.';

  @override
  String get mfaRequestFailed => 'Cela n’a pas fonctionné. Réessayez.';

  @override
  String get mfaEnrollError =>
      'Impossible de créer une clé d’authentification. Réessayez.';

  @override
  String get mfaNoRecoveryCodes =>
      'Le serveur n’a pas retourné les codes de récupération. Réessayez avant de quitter cet écran.';

  @override
  String get mfaCodesTitle => 'Sauvegardez vos codes de récupération';

  @override
  String get mfaCodesIntro =>
      'Ces dix codes ne seront plus affichés. Écrivez-les ou copiez-les dans un endroit sûr.';

  @override
  String get mfaCopyAllCodes => 'Copier tous les codes';

  @override
  String get mfaCodesCopied => 'Codes de récupération copiés';

  @override
  String get mfaCodesSavedCheckbox => 'J’ai gardé ces codes';

  @override
  String get mfaCodesConfirm => 'J’ai gardé ces codes';

  @override
  String get mfaCodesLeaveTitle => 'Quitter sans enregistrer ?';

  @override
  String get mfaCodesLeaveBody =>
      'Ces codes ne pourront plus être affichés. Si vous quittez maintenant, vous devrez générer de nouveaux codes dans les paramètres.';

  @override
  String get mfaCodesStay => 'Rester';

  @override
  String get mfaCodesLeave => 'Quitter quand même';

  @override
  String mfaCodesIssuedAt(String date) {
    return 'Créés le $date';
  }

  @override
  String mfaRecoveryCodeSemantics(int index) {
    return 'Code de récupération $index';
  }

  @override
  String get mfaRecoveryLink => 'Vous avez perdu votre authentificateur ?';

  @override
  String get mfaRecoveryTitle => 'Récupérer votre compte';

  @override
  String get mfaRecoveryIntro =>
      'Entrez l’adresse e-mail, le mot de passe et un code de récupération inutilisé pour ce compte. Cela désactive la vérification en deux étapes afin que vous puissiez la configurer à nouveau.';

  @override
  String get mfaRecoveryCodeLabel => 'Code de récupération';

  @override
  String get mfaRecoveryCodeHint => 'XXXX-XXXX-XXXX-XXXX';

  @override
  String get mfaRecoverySubmit => 'Récupérer le compte';

  @override
  String get mfaRecoveryInvalid =>
      'L’adresse e-mail, le mot de passe ou le code de récupération est incorrect.';

  @override
  String get mfaRecoveryNoToken =>
      'Le serveur n’a pas retourné de session de récupération. Réessayez.';

  @override
  String get mfaFieldsRequired =>
      'Saisissez l’adresse e-mail, le mot de passe et le code de récupération.';

  @override
  String get onboardingWelcomeTitle => 'Bienvenue sur OSRA';

  @override
  String get onboardingWelcomeBody =>
      'Mettez en place une protection pour votre enfant en trois petites étapes. Cela prend environ cinq minutes.';

  @override
  String get onboardingGetStarted => 'Commencer';

  @override
  String get onboardingSignInTitle => 'Se connecter ou créer un compte';

  @override
  String get onboardingSignInBody =>
      'Ce compte contrôle la protection de votre enfant. Connectez-vous ou créez votre compte familial ci-dessous.';

  @override
  String get onboardingWrongPassword =>
      'L’e-mail ou le mot de passe est incorrect. Vérifiez-le et réessayez.';

  @override
  String get onboardingInvalidMfaCode =>
      'Ce code d’authentification n’a pas été accepté. Vérifiez le code et réessayez.';

  @override
  String get onboardingNoNetwork =>
      'Impossible d’atteindre OSRA. Vérifiez votre connexion Internet et réessayez.';

  @override
  String get onboardingChildTitle => 'Ajoutez votre enfant';

  @override
  String get onboardingChildIntro =>
      'Entrez le nom et la date de naissance de votre enfant. Choisissez comment vous avez donné le consentement parental - le serveur nécessite le consentement avant qu’un enfant puisse être ajouté.';

  @override
  String get onboardingChildNameRequired => 'Entrez le nom de votre enfant.';

  @override
  String get onboardingAddChildContinue => 'Ajouter l’enfant et continuer';

  @override
  String get onboardingChildPrivacy =>
      'Le nom et la date de naissance de votre enfant sont stockés sur les serveurs d’OSRA. Le nom n’est utilisé que pour la protection et les rapports. La date de naissance n’est utilisée que pour appliquer les règles d’âge et mettre fin à la protection lorsque votre enfant devient majeur.';

  @override
  String get onboardingExistingChildren =>
      'Votre compte comprend déjà des enfants. Continuez pour associer un appareil.';

  @override
  String get onboardingConsentRequired =>
      'Le consentement parental est nécessaire pour cet enfant. Vérifiez les informations de consentement et réessayez.';

  @override
  String get onboardingOwnerOnly =>
      'Seul le propriétaire de la famille peut ajouter un enfant. Connectez-vous avec le compte propriétaire ou demandez au propriétaire d’ajouter cet enfant.';

  @override
  String get onboardingChildInvalid =>
      'Le serveur n’a pas pu ajouter cet enfant. Vérifiez le nom et la date de naissance, puis réessayez.';

  @override
  String get onboardingChildFailed =>
      'Impossible d’ajouter votre enfant. Vérifiez votre connexion et réessayez.';

  @override
  String get onboardingLeaveTitle => 'Revenir à l’écran de connexion ?';

  @override
  String get onboardingLeaveBody =>
      'Vous serez déconnecté. Tout ce que vous avez déjà ajouté reste sur votre compte.';

  @override
  String get onboardingLeaveStay => 'Rester';

  @override
  String get onboardingLeaveConfirm => 'Se déconnecter';

  @override
  String get onboardingPairTitle => 'Associer son appareil';

  @override
  String onboardingPairIntro(String childName) {
    return 'Ouvrez OSRA Kids sur le téléphone de $childName et choisissez Associer avec un code.';
  }

  @override
  String get onboardingPairSteps =>
      'Scannez ce code QR, ou tapez les six chiffres ci-dessous si l’appareil photo ne peut pas le scanner. Vous n’avez pas besoin de donner votre mot de passe à la personne qui tient le téléphone.';

  @override
  String get onboardingPairConfirm => 'Mon enfant a terminé l’association';

  @override
  String get onboardingPairWaiting =>
      'Appareil non associé pour le moment. Demandez à votre enfant de terminer sur son téléphone, puis appuyez à nouveau.';

  @override
  String get onboardingPairCheckFailed =>
      'Impossible de vérifier l’association pour le moment. Vérifiez votre connexion et appuyez à nouveau.';

  @override
  String get onboardingPairLater => 'Configurer plus tard';

  @override
  String get onboardingPairLaterNote =>
      'Vous pouvez associer l’appareil depuis le tableau de bord dès que le téléphone est prêt. La protection commence après l’association.';

  @override
  String pairingCodeSemantics(String code) {
    return 'Code d’association $code';
  }

  @override
  String get onboardingDoneStepTitle => 'Configuration';

  @override
  String get onboardingDoneTitle => 'Tout est prêt';

  @override
  String get onboardingDoneBody =>
      'Votre enfant est ajouté et son appareil est associé. Ouvrez le tableau de bord pour voir son état.';

  @override
  String get onboardingDonePendingTitle => 'Plus qu’une étape';

  @override
  String get onboardingDonePendingBody =>
      'Votre enfant est ajouté, mais son téléphone n’est pas encore associé. Vous pouvez l’associer à tout moment depuis le tableau de bord.';

  @override
  String get onboardingGoToDashboard => 'Aller au tableau de bord';

  @override
  String p06ProgressTitle(String childName) {
    return 'Terminer la configuration de l’appareil de $childName';
  }

  @override
  String p06ProgressCount(String confirmed, String total) {
    return '$confirmed sur $total confirmés';
  }

  @override
  String get p06ConfirmedOnPhone => 'Confirmé';

  @override
  String get p06WaitingForPhone => 'En attente';

  @override
  String get p06ShowMeHow => 'Montrez-moi comment';

  @override
  String p06GuideTitle(String childName) {
    return 'Terminez ces étapes sur l’appareil de $childName';
  }

  @override
  String p06GuideBody(String childName) {
    return 'Ouvrez OSRA Kids sur l’appareil de $childName et autorisez chaque élément. Cet écran se met à jour automatiquement à mesure que chacun est confirmé.';
  }

  @override
  String get p06BatteryWarning =>
      'Ce téléphone peut arrêter OSRA Kids pour économiser la batterie. Autorisez OSRA Kids à fonctionner en arrière-plan.';

  @override
  String p06AdminWarning(String childName) {
    return 'Le compte de $childName sur cet ordinateur est un compte administrateur et peut donc désactiver OSRA. Utilisez un compte standard pour une protection complète.';
  }

  @override
  String get p06NotYetIphone => 'Pas encore disponible sur iPhone';

  @override
  String get onboardingFinishSetupTitle => 'Terminer la configuration';

  @override
  String onboardingFinishSetupBody(String childName) {
    return 'Associez le téléphone de $childName pour activer la protection.';
  }

  @override
  String get onboardingPairNow => 'Associer maintenant';

  @override
  String get consentRecordSummary => 'Méthode, dates et retrait';

  @override
  String consentStatusSubtitle(String childName) {
    return 'Ce que le serveur a enregistré pour $childName.';
  }

  @override
  String get consentStateActive => 'Actif';

  @override
  String get consentStateExpiring => 'Expire bientôt';

  @override
  String get consentStateExpired => 'Expiré';

  @override
  String get consentStateRevoked => 'Retiré';

  @override
  String get consentStateMismatch => 'Région différente';

  @override
  String get consentStateNone => 'Aucun consentement enregistré';

  @override
  String get consentStateActiveDetail =>
      'Ce consentement autorise la surveillance et la collecte de données.';

  @override
  String consentStateExpiringDetail(String date) {
    return 'Ce consentement expire le $date. Après cette date, la collecte et les alertes s’arrêtent, sauf si vous donnez à nouveau votre consentement.';
  }

  @override
  String consentStateExpiredDetail(String date) {
    return 'Ce consentement a expiré le $date. La surveillance et la collecte restent arrêtées jusqu’à ce que vous donniez à nouveau votre consentement.';
  }

  @override
  String consentStateRevokedDetail(String date) {
    return 'Le consentement a été retiré le $date. La surveillance et la collecte restent arrêtées jusqu’à ce que vous donniez à nouveau votre consentement.';
  }

  @override
  String consentStateMismatchDetail(String record, String family) {
    return 'La juridiction du consentement ($record) diffère de celle de votre famille ($family). Ce consentement ne permet pas d’activer la surveillance.';
  }

  @override
  String get consentStateNoneDetail =>
      'Aucun consentement parental n’est enregistré pour cet enfant. Un consentement actif est nécessaire pour surveiller l’appareil et collecter des données.';

  @override
  String get consentJurisdictionLabel => 'Juridiction';

  @override
  String get consentGrantedLabel => 'Accordé';

  @override
  String get consentExpiryLabel => 'Expire le';

  @override
  String get consentNoExpiry => 'Sans date d’expiration';

  @override
  String get consentThirdPartyLabel => 'Partage avec des tiers';

  @override
  String get consentSharingOn => 'Activé';

  @override
  String get consentSharingOff => 'Désactivé';

  @override
  String get consentRevokedLabel => 'Retiré';

  @override
  String get consentNotRevoked => 'Non retiré';

  @override
  String get consentCurrentRecord => 'Consentement actuel';

  @override
  String get consentHistorySection => 'Consentements précédents';

  @override
  String consentHistoryGranted(String method, String date) {
    return '$method · accordé le $date';
  }

  @override
  String consentHistoryRevoked(String date) {
    return 'retiré le $date';
  }

  @override
  String consentHistoryExpired(String date) {
    return 'expiré le $date';
  }

  @override
  String get consentHistoryActive => 'actif';

  @override
  String get consentLoadFailed =>
      'Impossible de charger le consentement. Vérifiez votre connexion et réessayez.';

  @override
  String get consentGrantTitle => 'Donner à nouveau votre consentement';

  @override
  String get consentGrantAction => 'Donner votre consentement';

  @override
  String get consentGrantNote =>
      'La surveillance reste arrêtée tant qu’aucun nouveau consentement n’est enregistré. Un nouveau consentement relance la collecte sur les appareils de cet enfant.';

  @override
  String consentGrantRegion(String region) {
    return 'Enregistré dans la région de votre famille ($region). Le consentement d’une autre région ne permet pas d’activer la surveillance.';
  }

  @override
  String get consentGrantDone =>
      'Consentement enregistré. La surveillance reprend sur les appareils de cet enfant.';

  @override
  String get consentGrantFailed =>
      'Le consentement n’a pas été enregistré. Vérifiez votre connexion et réessayez.';

  @override
  String get consentGrantForbidden =>
      'Seule la personne responsable de la famille peut donner son consentement.';

  @override
  String get consentGrantBusy => 'Enregistrement…';

  @override
  String get consentRenewTitle => 'Renouveler le consentement';

  @override
  String get consentRenewNote =>
      'Le consentement expire bientôt. Renouvelez-le maintenant pour que la surveillance se poursuive sans interruption.';

  @override
  String get consentRegrantNotice =>
      'Confirmez que vous êtes le parent ou le représentant légal de cet enfant.';

  @override
  String get consentWithdrawAction => 'Retirer le consentement';

  @override
  String get consentWithdrawOnlyOwner =>
      'Seule la personne responsable de la famille peut retirer le consentement.';

  @override
  String get consentWithdrawUnavailable =>
      'Il n’y a aucun consentement actif à retirer.';

  @override
  String get consentWithdrawNote =>
      'Le retrait du consentement arrête la surveillance. Il ne supprime pas les données qui ont déjà été collectées.';

  @override
  String get consentRevokeTitle => 'Retirer le consentement ?';

  @override
  String consentRevokeWarning(String childName) {
    return 'La surveillance de $childName s’arrêtera. L’appareil restera associé et vous pourrez donner à nouveau votre consentement plus tard.';
  }

  @override
  String get consentRevokeStopsTitle => 'Ce qui s’arrête immédiatement';

  @override
  String get consentRevokeStopsCollection =>
      'La collecte de nouvelles données s’arrête : localisation, activité dans les apps et sur le web, et analyse des conversations.';

  @override
  String get consentRevokeStopsAlerts =>
      'Les alertes de sécurité s’arrêtent, y compris les SOS, les alertes de temps d’écran et celles des sites bloqués.';

  @override
  String get consentRevokeStopsRules =>
      'La surveillance est mise en pause sur chaque appareil. Les règles enregistrées restent, mais ne sont pas appliquées tant que le consentement n’est pas à nouveau accordé.';

  @override
  String get consentRevokeKeepsSafe =>
      'Vous pouvez toujours déverrouiller l’appareil de votre enfant et mettre fin à la pause après avoir retiré votre consentement.';

  @override
  String get consentRevokeDataTitle =>
      'Qu’advient-il des données déjà collectées';

  @override
  String get consentRevokeDataRetained =>
      'Rien n’est supprimé ni anonymisé pour le moment. Les rapports, les alertes et l’historique de localisation déjà collectés restent dans votre compte familial jusqu’à la fin des délais indiqués ci-dessous.';

  @override
  String get consentRevokeDataRetention =>
      'L’historique de localisation, ainsi que toute position envoyée avec un SOS, est supprimé après 30 jours. L’activité des applications et des sites Web, les recherches et les extraits de messages sont supprimés après 90 jours. Les alertes et les totaux quotidiens d’utilisation des applications sont supprimés après 12 mois. Si vous supprimez le profil de votre enfant ou votre compte familial, ces données sont supprimées plus tôt.';

  @override
  String get consentRevokeDataErase =>
      'La suppression du profil de votre enfant est une action distincte qui retire immédiatement ses données de votre compte familial. Les sauvegardes chiffrées expirent après 14 jours. Cette action ne fait pas partie du retrait du consentement.';

  @override
  String consentRevokeTypePrompt(String childName) {
    return 'Tapez $childName pour confirmer';
  }

  @override
  String get consentRevokeTypeHint => 'Le nom doit correspondre.';

  @override
  String consentRevokeMismatch(String childName) {
    return 'Cela ne correspond pas à $childName.';
  }

  @override
  String get consentRevokeSubmit => 'Retirer le consentement maintenant';

  @override
  String get consentRevokeCancel => 'Conserver le consentement';

  @override
  String get consentRevokeBusy => 'Retrait en cours…';

  @override
  String get consentRevokeFailed =>
      'Impossible de retirer votre consentement. Rien n’a été changé. Vérifiez votre connexion et réessayez.';

  @override
  String get consentRevokeForbidden =>
      'Seule la personne responsable de la famille peut retirer le consentement. Rien n’a été changé.';

  @override
  String get consentRevokeDone =>
      'Consentement retiré. La surveillance est suspendue.';

  @override
  String get consentRevokeNoActive =>
      'Il n’y avait aucun consentement actif. Rien n’a changé.';

  @override
  String consentRevokeDevices(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Mise en pause programmée pour $count appareils.',
      one: 'Mise en pause programmée pour 1 appareil.',
      zero: 'Aucun appareil n’était connecté.',
    );
    return '$_temp0';
  }

  @override
  String get consentChildNameMissing =>
      'Impossible de charger le nom de votre enfant. Revenez en arrière et réessayez.';

  @override
  String get refresh => 'Actualiser';

  @override
  String get searchSafetyTitle => 'Sécurité des recherches';

  @override
  String get searchSafetyLoadFailed =>
      'Impossible de charger l’activité de recherche. Vérifiez votre connexion et réessayez.';

  @override
  String get searchSafetyEmptyTitle => 'Aucune recherche signalée détectée';

  @override
  String get searchSafetyEmptyBody =>
      'L’activation forcée de SafeSearch et l’inspection du contenu sont actives sur tous les navigateurs et applications pris en charge.';

  @override
  String get searchSafetyVaultNotice =>
      'OSRA stocke les recherches sous forme chiffrée et les vérifie pour repérer des signes de danger.';

  @override
  String searchSafetyFlaggedCount(int count) {
    return 'Recherches signalées ($count)';
  }

  @override
  String get searchSafetyEngineFallback => 'Recherche';

  @override
  String get searchSafetyEmptyQuery => '(Requête vide)';

  @override
  String get searchSafetyViewVault => 'Voir les détails';

  @override
  String searchSafetyVaultTitle(String query) {
    return 'Recherche : \"$query\"';
  }

  @override
  String get digestPrefsTitle => 'Préférences du résumé';

  @override
  String get digestPrefsLoadFailed =>
      'Impossible de charger les paramètres du résumé. Vérifiez votre connexion et réessayez.';

  @override
  String get digestPrefsDailyTitle => 'Résumé quotidien par e-mail';

  @override
  String get digestPrefsDailyBody => 'Un petit résumé chaque soir';

  @override
  String get digestPrefsWeeklyTitle => 'Résumé hebdomadaire par e-mail';

  @override
  String get digestPrefsWeeklyBody =>
      'Un résumé plus approfondi une fois par semaine';

  @override
  String get digestPrefsPushTitle => 'Notifications push';

  @override
  String get digestPrefsPushBody => 'Alertes critiques par notification push';

  @override
  String get digestPrefsEmailsLabel => 'Adresses e-mail pour le résumé';

  @override
  String get digestPrefsEmailsHelper => 'Pour le résumé';

  @override
  String get digestPrefsAddEmail => 'Ajouter une adresse e-mail';

  @override
  String get digestPrefsConfirmationSent =>
      'Confirmation envoyée — cette adresse ne recevra aucun résumé tant qu’elle ne sera pas confirmée';

  @override
  String get digestPrefsNotSent =>
      'Non envoyé. Enregistrez à nouveau pour réessayer.';

  @override
  String get digestPrefsConfirmationLimited =>
      'Pas encore envoyé : trop de confirmations sont en attente. Réessayez demain.';

  @override
  String get digestPrefsTimezoneTitle =>
      'Fuseau horaire du résumé (heure locale d’envoi)';

  @override
  String get digestPrefsTimezoneLabel => 'Fuseau horaire';

  @override
  String get digestPrefsTimezoneLoading => 'Chargement...';

  @override
  String get digestPrefsSendHour =>
      'Le résumé est envoyé à l’heure indiquée ci-dessous, dans votre fuseau horaire local.';

  @override
  String get digestPrefsSavingSuffix => 'enregistrement…';

  @override
  String get digestPrefsSaving => 'Enregistrement…';

  @override
  String get digestPrefsSave => 'Enregistrer les préférences';

  @override
  String get digestPrefsRendering => 'Génération…';

  @override
  String get digestPrefsSendNow => 'Envoyer le résumé de test maintenant';

  @override
  String get digestPrefsSaved => 'Préférences de résumé sauvegardées';

  @override
  String get digestPrefsSaveFailed =>
      'Impossible d’enregistrer les paramètres du résumé. Vérifiez votre connexion et réessayez.';

  @override
  String digestPrefsTimezoneSet(String zone) {
    return 'Fuseau horaire du récapitulatif : $zone';
  }

  @override
  String get digestPrefsTimezoneFailed =>
      'Impossible de mettre à jour le fuseau horaire. Vérifiez votre connexion et réessayez.';

  @override
  String get digestPrefsTestTitle => 'Résumé de test';

  @override
  String get digestPrefsClose => 'Fermer';

  @override
  String get digestPrefsSendFailed =>
      'Impossible d’envoyer le résumé de test. Vérifiez votre connexion et réessayez.';

  @override
  String get digestPrefsNoDigests => 'Aucun résumé généré';

  @override
  String get digestPrefsChildFallback => 'Enfant';

  @override
  String get mfaResetTitle => 'Réinitialiser la vérification en deux étapes';

  @override
  String get mfaResetIntro =>
      'Utilisez cette option uniquement si vous avez perdu votre authentificateur et tous vos codes de récupération. Vous aurez besoin du mot de passe de votre compte, de l’accès à l’adresse e-mail associée, ainsi que de l’un des éléments suivants : un code affiché sur le téléphone de votre enfant, ou l’approbation d’un autre propriétaire ou co-parent depuis son application. Un délai d’attente de 72 heures s’applique ensuite avant la réinitialisation de la vérification en deux étapes.';

  @override
  String get mfaResetSubmit => 'Demander une réinitialisation';

  @override
  String get mfaResetFieldsRequired =>
      'Entrez votre email et votre mot de passe.';

  @override
  String get mfaResetInvalidCredentials =>
      'L’adresse e-mail ou le mot de passe est incorrect.';

  @override
  String get mfaResetMfaNotEnabled =>
      'La vérification en deux étapes est désactivée pour ce compte, il n’y a donc rien à réinitialiser. Connectez-vous avec votre mot de passe.';

  @override
  String get mfaResetNoWitness =>
      'Ce compte n’a pas de témoin familial : aucun appareil enfant associé et aucun autre propriétaire ou co-parent. Sans témoin familial, la vérification en deux étapes ne peut pas être réinitialisée. Si le téléphone de l’enfant n’est plus associé, vous pouvez créer un nouveau compte avec une autre adresse e-mail.';

  @override
  String get mfaResetAlreadyPending =>
      'Une réinitialisation de ce compte est déjà dans sa période d’attente de 72 heures et ne peut pas être remplacée. Terminez-la, ou annulez-la avec le lien figurant dans l’e-mail correspondant.';

  @override
  String get mfaResetLimitReached =>
      'Vous pouvez demander au plus trois réinitialisations en 30 jours. Ce compte les a toutes utilisées pour le moment.';

  @override
  String get mfaResetLinkExpired => 'Ce lien a expiré ou a déjà été utilisé.';

  @override
  String get mfaResetEntry =>
      'Plus aucun code de récupération ? Demander une réinitialisation';

  @override
  String get mfaResetSettingsEntry =>
      'Vous avez perdu votre authentificateur et vos codes de récupération ?';

  @override
  String get mfaResetSetupNote =>
      'Si vous perdez votre méthode de connexion et tous ces codes, vous ne pourrez retrouver l’accès qu’avec l’aide de votre famille : un code sur le téléphone associé d’un enfant, ou l’approbation d’un autre propriétaire ou co-parent.';

  @override
  String get mfaResetWaitingTitle => 'Réinitialisation en cours';

  @override
  String get mfaResetStageMailboxTitle => 'Vérifiez votre email';

  @override
  String get mfaResetStageMailboxBody =>
      'Ouvrez le lien de réinitialisation envoyé à l’e-mail de ce compte dans les 30 minutes. L’ouverture du lien place un code à 8 chiffres sur le téléphone de votre enfant. Si un autre parent doit approuver à la place, il doit le faire à partir de son application.';

  @override
  String mfaResetMailboxExpires(String time) {
    return 'Le lien est valide jusqu’à $time.';
  }

  @override
  String mfaResetMailboxLinkGrace(String time) {
    return 'Le lien a expiré à $time. Si vous l’avez ouvert avant, entrez le code maintenant: il fonctionne pendant 10 minutes après l’ouverture du lien.';
  }

  @override
  String get mfaResetCancelHint =>
      'Pour arrêter cette demande, ouvrez le lien d’annulation dans n’importe quel e-mail à ce sujet. Se connecter avec votre authentificateur l’annule également.';

  @override
  String get mfaResetStageWitnessTitle =>
      'Entrez le code affiché sur le téléphone de votre enfant';

  @override
  String get mfaResetStageWitnessBody =>
      'Le code est de 8 chiffres et est valable 10 minutes.';

  @override
  String mfaResetCodeExpires(String time) {
    return 'Le code est valide jusqu’à $time.';
  }

  @override
  String mfaResetAwaitingCoParent(String time) {
    return 'En attente de l’approbation d’un autre parent de votre famille avant $time.';
  }

  @override
  String get mfaResetHaveCode => 'J’ai le code';

  @override
  String get mfaResetEnterCode => 'Entrez le code';

  @override
  String get mfaResetStageWindowTitle => 'L’attente de 72 heures a commencé';

  @override
  String get mfaResetStageWindowBody =>
      'La vérification en deux étapes sera réinitialisée à la fin de l’attente, à moins que la demande ne soit annulée avant cette date.';

  @override
  String mfaResetWindowEndsAt(String time) {
    return 'L’attente se termine à $time.';
  }

  @override
  String get mfaResetWindowDue =>
      'L’attente est terminée. Vous pouvez terminer la réinitialisation maintenant.';

  @override
  String get mfaResetDeadlinePassed =>
      'Ce lien ou ce code a expiré. Une nouvelle demande remplace celle-ci.';

  @override
  String get mfaResetFinish => 'Terminer la réinitialisation';

  @override
  String get mfaResetCancelKeep => 'Continuer à attendre';

  @override
  String get mfaResetRequestNotFound => 'Cette demande n’existe plus.';

  @override
  String get mfaResetRequestNotOpen =>
      'Cette demande n’est plus ouverte. Recommencez depuis le début.';

  @override
  String get mfaResetRequestExpired =>
      'Cette demande a expiré. Recommencez depuis le début.';

  @override
  String get mfaResetRequestCompleted => 'Cette demande a déjà été effectuée.';

  @override
  String get mfaResetRequestCancelled => 'Cette demande a été annulée.';

  @override
  String get mfaResetWitnessRequired =>
      'L’étape de vérification par un témoin familial n’est pas encore terminée.';

  @override
  String get mfaResetWindowOpen =>
      'L’attente n’est pas encore terminée. Rien n’a changé.';

  @override
  String get mfaResetWitnessDispatchFailed =>
      'Le code n’a pas pu être envoyé au téléphone de votre enfant. Demandez à nouveau une réinitialisation dans un instant.';

  @override
  String get mfaResetUnavailable =>
      'Le service de réinitialisation n’est pas disponible pour le moment. Réessayez dans un instant.';

  @override
  String get mfaResetFinishTitle => 'Terminer la réinitialisation';

  @override
  String get mfaResetFinishBody =>
      'Entrez l’adresse e-mail et le mot de passe de ce compte. La vérification en deux étapes sera effacée et vous configurerez un nouvel authentificateur.';

  @override
  String get mfaResetFinishSubmit =>
      'Réinitialiser la vérification en deux étapes';

  @override
  String get mfaResetWitnessTitle => 'Entrez le code de réinitialisation';

  @override
  String get mfaResetWitnessIntro =>
      'Tapez le code à 8 chiffres affiché sur le téléphone de votre enfant. Il est valide pendant 10 minutes, et cinq codes erronés terminent cette demande.';

  @override
  String get mfaResetWitnessLabel => 'Code à 8 chiffres';

  @override
  String get mfaResetWitnessSubmit => 'Vérifier le code';

  @override
  String get mfaResetWitnessEnterCode => 'Entrez le code à 8 chiffres.';

  @override
  String get mfaResetWitnessInvalid =>
      'Ce code n’a pas été accepté ou a expiré. Vérifiez le code sur le téléphone de votre enfant et réessayez.';

  @override
  String mfaResetWitnessAttemptsLeft(int count) {
    return 'Ce code n’a pas été accepté. Tentatives restantes: $count.';
  }

  @override
  String get mfaResetWitnessTooMany =>
      'Trop de codes erronés. Cette demande est terminée ; recommencez depuis le début.';

  @override
  String get mfaResetApproveTitle =>
      'Approuver une demande de réinitialisation';

  @override
  String get mfaResetApproveIntro =>
      'Un autre parent de votre famille a demandé à réinitialiser sa vérification en deux étapes après avoir perdu son authentificateur et ses codes de récupération. Votre approbation déclenche un délai d’attente de 72 heures. Si ce parent se connecte pendant ce délai, la demande est annulée.';

  @override
  String get mfaResetApproveAction => 'Approuver';

  @override
  String get mfaResetDeclineAction => 'Refuser';

  @override
  String get mfaResetDeclineTitle => 'Refuser cette demande ?';

  @override
  String get mfaResetDeclineBody =>
      'La réinitialisation ne se produira pas et la vérification en deux étapes reste telle quelle.';

  @override
  String get mfaResetDeclineConfirm => 'Refuser la demande';

  @override
  String get mfaResetApproved => 'Approuvé. L’attente de 72 heures a commencé.';

  @override
  String get mfaResetDeclined => 'Refusée. La demande a été annulée.';

  @override
  String get mfaResetApproveRole =>
      'Seul un propriétaire ou un co-parent peut approuver ou refuser une demande de réinitialisation.';

  @override
  String get mfaResetApproveForbidden =>
      'Vous ne pouvez pas approuver ou refuser cette demande.';

  @override
  String get mfaResetApproveNeedsId =>
      'Ouvrez cet écran à partir de la notification de la demande.';

  @override
  String mfaResetApproveIntroNamed(String name, String role) {
    return '$name ($role) a demandé à réinitialiser sa vérification en deux étapes après avoir perdu son authentificateur et ses codes de récupération. Votre approbation déclenche un délai d’attente de 72 heures. Une connexion de $name pendant ce délai annule la demande.';
  }

  @override
  String get mfaResetApproveAlready =>
      'Cette demande a déjà son témoin. Le délai de 72 heures est en cours ; vous pouvez encore la refuser pour l’annuler.';

  @override
  String get mfaResetRoleOwner => 'propriétaire';

  @override
  String get mfaResetRoleCoParent => 'coparent';

  @override
  String get mfaResetRoleGuardian => 'tuteur';

  @override
  String get mfaResetRoleFamilyMember => 'membre de la famille';

  @override
  String get mfaResetPendingSectionTitle =>
      'Demandes de réinitialisation en attente';

  @override
  String mfaResetPendingBanner(String name, String role) {
    return '$name ($role) a demandé à réinitialiser sa vérification en deux étapes.';
  }

  @override
  String get mfaResetPendingReview => 'Examiner';

  @override
  String mfaResetPendingMore(int count) {
    return 'et $count de plus';
  }

  @override
  String mfaResetPendingAlreadyWaiting(String role) {
    return '$role : la personne de confiance a confirmé. Le délai de 72 heures est en cours.';
  }

  @override
  String get mfaResetResumeTitle => 'Continuez votre réinitialisation';

  @override
  String get mfaResetResumeBody =>
      'Une demande de réinitialisation provenant de ce téléphone est toujours en cours. Saisissez le mot de passe de votre compte pour voir où elle en est. Ce mot de passe sert uniquement à cette vérification et n’est pas enregistré.';

  @override
  String get mfaResetResumePasswordRequired =>
      'Entrez votre mot de passe pour continuer.';

  @override
  String get mfaResetResumeSubmit => 'Poursuivre';

  @override
  String get mfaResetResumeNone =>
      'Il n’y a pas de demande de réinitialisation enregistrée sur ce téléphone.';

  @override
  String get mfaResetStartNewRequest => 'Démarrer une nouvelle demande';

  @override
  String get mfaResetTerminalTitle =>
      'Cette demande de réinitialisation est terminée';

  @override
  String get mfaResetTerminalSigninCancelled =>
      'Une connexion réussie annule une demande de réinitialisation, donc rien n’a été changé. Si vous avez encore besoin de réinitialiser la vérification en deux étapes, démarrez une nouvelle demande.';

  @override
  String get mfaResetTerminalCancelled =>
      'Cette demande a été annulée, donc rien n’a été changé. Si vous avez encore besoin de réinitialiser la vérification en deux étapes, démarrez une nouvelle demande.';

  @override
  String get mfaResetTerminalExpired =>
      'Cette demande a expiré avant d’aboutir, donc rien n’a été modifié. Démarrez une nouvelle demande lorsque vous serez prêt.';

  @override
  String get mfaResetTerminalTooManyAttempts =>
      'Cinq codes erronés ont mis fin à cette demande, donc rien n’a été modifié. Assurez-vous d’avoir auprès de vous l’enfant dont le téléphone affiche le code, puis démarrez une nouvelle demande.';

  @override
  String get mfaResetTerminalCompleted =>
      'Cette réinitialisation est terminée. Connectez-vous avec votre nouvel authentificateur ; si vous ne l’avez pas encore configuré, faites-le d’abord.';

  @override
  String get mfaResetTerminalNotFound =>
      'Cette demande n’existe plus, donc rien n’a été modifié. Recommencez depuis le début.';

  @override
  String get mfaResetTerminalUnknown =>
      'Cette demande ne peut pas se poursuivre et rien n’a été modifié. Démarrez une nouvelle demande.';

  @override
  String get mfaResetStageWitnessTitleResumed =>
      'En attente de l’étape du témoin';

  @override
  String get mfaResetStageWitnessBodyResumed =>
      'Si un code à 8 chiffres s’affiche sur le téléphone de votre enfant, saisissez-le ci-dessous. Si un autre propriétaire ou coparent approuve à la place, il doit le faire depuis son application ; cette demande avancera alors automatiquement.';

  @override
  String get digestPrefsSendHourLabel => 'Heure d’envoi';

  @override
  String get alertTitleSos => 'Alerte SOS déclenchée';

  @override
  String get alertTitleBlockedSite => 'Site bloqué';

  @override
  String get alertTitleSuggestiveSite =>
      'A consulté un site qui pourrait ne pas convenir à son âge';

  @override
  String alertBodySuggestiveSite(String childName, String site) {
    return '$childName a ouvert $site.';
  }

  @override
  String get alertActionBlockSite => 'Bloquer ce site';

  @override
  String alertActionBlockSiteDone(String childName) {
    return 'Bloqué pour $childName';
  }

  @override
  String get alertActionBlockSiteFailed =>
      'Impossible de bloquer ce site. Réessayez.';

  @override
  String get blockedSiteNamesNotCollected =>
      'Les noms des sites ne sont pas encore collectés ; seul le blocage est donc affiché.';

  @override
  String get blockedSiteNameDeleted =>
      'Le nom du site est supprimé après 90 jours.';

  @override
  String get blockedSiteNameWithheld =>
      'Le propriétaire de votre famille peut vous donner accès aux noms des sites.';

  @override
  String alertBodySuggestiveSiteNoName(String childName) {
    return '$childName a ouvert un site qui pourrait ne pas convenir à son âge.';
  }

  @override
  String get alertTitleDailyLimit => 'Limite quotidienne atteinte';

  @override
  String get alertTitleAppBlocked => 'App bloquée';

  @override
  String get alertTitleTimeRequest => 'Demande de temps supplémentaire';

  @override
  String get alertTitleGeofence => 'Alerte de lieu';

  @override
  String get alertTitleAiConcern => 'Contenu préoccupant';

  @override
  String get alertTitleCyberbullying => 'Cyberharcèlement possible';

  @override
  String get alertTitleSelfHarm => 'Risque possible d’automutilation';

  @override
  String get alertTitleGrooming =>
      'Sollicitation à des fins sexuelles possible';

  @override
  String get alertTitleTamper => 'Protection altérée';

  @override
  String get alertTitleBlockBypass => 'Une application a contourné le blocage';

  @override
  String get alertCallBypassNote =>
      'L’application d’appel a été bloquée, mais l’appel s’est poursuivi sous l’écran de blocage. OSRA ne peut pas mettre fin à l’appel d’une autre application ; l’écran reste donc bloqué jusqu’à la fin de l’appel.';

  @override
  String get alertTitleDataCleared =>
      'Les données d’OSRA Kids ont été effacées sur un téléphone';

  @override
  String get alertTitleAppUninstalled => 'OSRA Kids a été désinstallé';

  @override
  String get alertTitleLockScreenMissing =>
      'L’écran de verrouillage ne s’affiche pas';

  @override
  String get alertTitleProtectionRemovedForUninstall =>
      'Protection OSRA désactivée';

  @override
  String get alertTitleVpnDetected => 'VPN détecté';

  @override
  String get alertTitleInstallRequest => 'Nouvelle application installée';

  @override
  String get alertTitleAppFirstUsed =>
      'Nouvelle application utilisée pour la première fois';

  @override
  String get alertTitleUnknownContact => 'Contact inconnu';

  @override
  String get alertTitleGeneric => 'Alerte';

  @override
  String get alertPushTitleGeneric => 'Alerte OSRA';

  @override
  String get alertPushBodyGeneric =>
      'Ouvrez OSRA pour voir les détails.\nVotre famille protégée à tout moment.';

  @override
  String alertSosWhereMinutes(int n, String coords) {
    String _temp0 = intl.Intl.pluralLogic(
      n,
      locale: localeName,
      other: 'Dernière position : $coords, il y a $n min',
      one: 'Dernière position : $coords, il y a 1 min',
    );
    return '$_temp0';
  }

  @override
  String alertSosWhereHours(int n, String coords) {
    String _temp0 = intl.Intl.pluralLogic(
      n,
      locale: localeName,
      other: 'Dernière position : $coords, il y a plus de $n heures',
      one: 'Dernière position : $coords, il y a plus d’une heure',
    );
    return '$_temp0';
  }

  @override
  String alertSosBannerToday(String time) {
    return 'À $time.';
  }

  @override
  String alertSosBannerTodayLate(String time) {
    return 'À $time. Arrivée en retard.';
  }

  @override
  String alertSosBannerYesterday(String time) {
    return 'Hier à $time.';
  }

  @override
  String alertSosBannerYesterdayLate(String time) {
    return 'Hier à $time. Arrivée en retard.';
  }

  @override
  String alertSosBannerDate(String date, String time) {
    return 'Le $date à $time.';
  }

  @override
  String alertSosBannerDateLate(String date, String time) {
    return 'Le $date à $time. Arrivée en retard.';
  }

  @override
  String alertSosReceivedToday(String time) {
    return 'Reçue à $time.';
  }

  @override
  String alertSosReceivedYesterday(String time) {
    return 'Reçue hier à $time.';
  }

  @override
  String alertSosReceivedDate(String date, String time) {
    return 'Reçue le $date à $time.';
  }

  @override
  String alertSosReceivedWhen(String when) {
    return 'SOS reçu $when.';
  }

  @override
  String get alertSosLocationNoTime =>
      'L’heure de cette position est inconnue. Touchez pour l’afficher sur la carte.';

  @override
  String alertSosWhereNoTime(String coords) {
    return 'Dernière position : $coords. L’heure de cette position est inconnue.';
  }

  @override
  String alertSosPressedWhen(String when) {
    return 'SOS déclenché $when.';
  }

  @override
  String alertSosPressedLate(String when) {
    return 'SOS déclenché $when. L’alerte est arrivée en retard.';
  }

  @override
  String alertSosLocationMinutes(int n) {
    String _temp0 = intl.Intl.pluralLogic(
      n,
      locale: localeName,
      other:
          'Position relevée il y a $n min. Touchez pour l’afficher sur la carte.',
      one:
          'Position relevée il y a 1 min. Touchez pour l’afficher sur la carte.',
    );
    return '$_temp0';
  }

  @override
  String alertSosLocationHours(int n) {
    String _temp0 = intl.Intl.pluralLogic(
      n,
      locale: localeName,
      other:
          'Position relevée il y a plus de $n heures. Touchez pour l’afficher sur la carte.',
      one:
          'Position relevée il y a plus d’une heure. Touchez pour l’afficher sur la carte.',
    );
    return '$_temp0';
  }

  @override
  String alertLocationAccuracy(int m) {
    return 'précision d’environ $m m';
  }

  @override
  String get alertCopyCoordinates => 'Copier les coordonnées';

  @override
  String get alertCoordinatesCopied => 'Coordonnées copiées';

  @override
  String get alertOpenInMaps => 'Ouvrir dans Maps';

  @override
  String get alertShowOnMap => 'Afficher sur la carte';

  @override
  String get riskSelfHarm => 'Automutilation';

  @override
  String get riskSubstanceUse => 'Consommation de substances';

  @override
  String get riskSubstanceAbuse => 'Abus de substances';

  @override
  String get riskAdultContent => 'Contenu pour adultes';

  @override
  String get riskSexualContent => 'Contenu sexuel';

  @override
  String get riskCyberbullying => 'Cyberharcèlement';

  @override
  String get riskGrooming => 'Sollicitation à des fins sexuelles';

  @override
  String get riskViolence => 'Violence';

  @override
  String get riskHateSpeech => 'Discours de haine';

  @override
  String get riskAiConcern => 'Contenu préoccupant';

  @override
  String get riskLateNight => 'Tard dans la nuit';

  @override
  String get phoneSetupOtherSpaceClone =>
      'Ce téléphone dispose d’un espace sécurisé qui peut exécuter plusieurs copies d’une même app. OSRA risque de ne pas pouvoir surveiller cet espace tant qu’il est activé dans les paramètres du téléphone.';

  @override
  String get phoneSetupOtherSpaceWork =>
      'Ce téléphone a un profil professionnel.';

  @override
  String get phoneSetupOtherSpaceOther =>
      'Ce téléphone dispose d’un autre espace. OSRA risque de ne pas pouvoir accéder aux applications qui s’y trouvent.';

  @override
  String get phoneSetupTitle => 'Configuration du téléphone';

  @override
  String get phoneSetupNeverReported =>
      'Ce téléphone n’a pas encore indiqué ce qu’il peut faire.';

  @override
  String phoneSetupReported(Object age) {
    return 'Mis à jour : $age';
  }

  @override
  String phoneSetupStale(Object age) {
    return 'Dernière mise à jour : $age. Le téléphone n’a peut-être pas encore pris en compte les changements.';
  }

  @override
  String get phoneSetupFixList => 'Points à corriger sur le téléphone';

  @override
  String get phoneSetupNothingMissing =>
      'Toutes les autorisations dont ce téléphone a besoin sont en place.';

  @override
  String phoneSetupOtherSpaces(Object count) {
    return 'Autres espaces disponibles sur ce téléphone : $count';
  }

  @override
  String get phoneSetupFeatureLockScreen => 'Écran de verrouillage';

  @override
  String get phoneSetupFeaturePauseScreen => 'Écran de pause';

  @override
  String get phoneSetupFeatureAppBlocking => 'Blocage des applications';

  @override
  String get phoneSetupFeatureScreenTime => 'Temps d’écran';

  @override
  String get phoneSetupFeatureWebFilter => 'Filtre Web';

  @override
  String get phoneSetupFeaturePauseInternet =>
      'Suspension de l’accès à Internet';

  @override
  String get phoneSetupFeatureLocation => 'Localisation';

  @override
  String get phoneSetupFeatureUninstallGuard =>
      'Protection contre la désinstallation';

  @override
  String get phoneSetupFeatureNotificationScan => 'Analyse des notifications';

  @override
  String get phoneSetupFeatureCallSmsLog => 'Appels et SMS';

  @override
  String get phoneSetupFeatureChildAccountAdmin => 'Compte standard';

  @override
  String get phoneSetupStateReady => 'Prêt';

  @override
  String get phoneSetupStateDegraded => 'Limité';

  @override
  String get phoneSetupStateUnavailable => 'Non disponible';

  @override
  String get phoneSetupStateNotSupported => 'Pas dans cette version';

  @override
  String get grantAccessibility => 'Service d’accessibilité';

  @override
  String get grantUsageAccess => 'Accès aux données d’utilisation';

  @override
  String get grantOverlay => 'Afficher par-dessus d’autres applications';

  @override
  String get grantDeviceAdmin => 'Administrateur de l’appareil';

  @override
  String get grantWebFilter => 'Filtre Web';

  @override
  String get grantLocation => 'Localisation (Toujours autoriser)';

  @override
  String get grantPrivateDns => 'DNS privé';

  @override
  String get grantBattery => 'Batterie : sans restriction';

  @override
  String get grantUsbDebugging => 'Débogage USB désactivé';

  @override
  String get grantInstallUpdates =>
      'Autoriser OSRA Kids à installer ses mises à jour';

  @override
  String get phoneSetupUpdateStale =>
      'Ce téléphone n’a pas pu vérifier la dernière mise à jour d’OSRA Kids.';

  @override
  String get updateWindowsFirstTitle => 'Mettez d’abord Windows à jour';

  @override
  String get updateWindowsFirstBody =>
      'OSRA Kids ne peut pas se mettre à jour sur cet ordinateur tant que toutes les mises à jour de Windows ne sont pas installées.';

  @override
  String get phoneSetupRulesNotActive =>
      'Vos dernières règles ne sont pas encore actives sur cet iPhone. Ouvrez OSRA Kids sur l’appareil pendant qu’il est connecté à Internet : l’app réessaiera.';

  @override
  String get grantNotificationListener => 'Accès aux notifications';

  @override
  String get grantNotifications => 'Notifications OSRA Kids';

  @override
  String phoneSetupOffSince(String time) {
    return 'Désactivées depuis $time';
  }

  @override
  String get grantFullScreenIntent => 'Alertes plein écran';

  @override
  String get grantMiuiPopup => 'Fenêtres pop-up en arrière-plan';

  @override
  String get grantFamilyControls => 'Temps d’écran (contrôle parental)';

  @override
  String get grantBackgroundRefresh => 'Actualisation en arrière-plan';

  @override
  String get appGroupsTitle => 'Groupes d’applications sur cet iPhone';

  @override
  String get appsTabAndroidHeading => 'Applications Android';

  @override
  String get appsTabIphoneHeading => 'Applications iPhone';

  @override
  String get appGroupsEditorNote =>
      'Gérez les applications iPhone depuis l’onglet Applications. Les règles de cet écran s’appliquent uniquement aux applications Android.';

  @override
  String get appGroupsBlockOnlyAdds =>
      'Désactiver cette option ne lève pas un blocage défini directement sur l’iPhone.';

  @override
  String appGroupsCounts(Object apps, Object categories, Object sites) {
    return 'Applications $apps · Catégories $categories · Sites Web $sites';
  }

  @override
  String get appGroupsBlock => 'Bloquer';

  @override
  String get appGroupsSaveFailed =>
      'Impossible d’enregistrer la modification. Réessayez.';

  @override
  String get setupMonitoringTitle => 'Quelles apps OSRA doit-il surveiller ?';

  @override
  String get setupMonitoringAppBarTitle => 'Applications sociales';

  @override
  String get setupMonitoringIntro =>
      'OSRA vérifie les messages de ces apps pour repérer des signes de harcèlement, de sollicitation à des fins sexuelles ou d’automutilation. OSRA vous avertit si un message est préoccupant. Choisissez les apps à surveiller. Vous pouvez modifier cette sélection dans les règles.';

  @override
  String get setupMonitoringConsent =>
      'Un extrait de message signalé est conservé pendant 90 jours et une alerte pendant 12 mois. Rien n’est lu à partir d’une application que vous décochez.';

  @override
  String get setupMonitoringContinue => 'Poursuivre';

  @override
  String get appRuleHiddenOnIphone =>
      'Sur l’iPhone, cette application est masquée au lieu d’afficher l’écran OSRA Kids.';

  @override
  String get alertTitleRing => 'Sonnerie du téléphone';

  @override
  String alertBodyRingChildDismissed(int count) {
    final intl.NumberFormat countNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String countString = countNumberFormat.format(count);

    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other:
          'L’alerte de sonnerie a été fermée $countString fois sur le téléphone. Il sonne toujours.',
      one:
          'L’alerte de sonnerie a été fermée sur le téléphone. Il sonne à nouveau.',
    );
    return '$_temp0';
  }

  @override
  String get alertBodyRingPinStopped =>
      'La sonnerie a été arrêtée sur le téléphone avec le code parental.';

  @override
  String get alertBodyRingParentStopped =>
      'Un parent a arrêté la sonnerie depuis l’application OSRA.';

  @override
  String get alertBodyRingTimedOut =>
      'La sonnerie s’est arrêtée d’elle-même au bout de 5 minutes.';

  @override
  String get alertBodyRingAfterRestart =>
      'La sonnerie s’est terminée après le redémarrage du téléphone.';

  @override
  String get commandRefusedRingUnsupportedOs =>
      'Cet iPhone ne peut pas encore sonner. Il a besoin d’iOS 26 ou version ultérieure.';

  @override
  String commandRefusedRingAlarmPermission(String device) {
    return '$device n’a pas sonné : la sonnerie est désactivée sur cet appareil. Demandez à votre enfant d’y ouvrir OSRA Kids et d’activer la sonnerie dans Réglages.';
  }

  @override
  String get webSiteNamesOnlyNote =>
      'Noms des sites et services en ligne auxquels ce téléphone s’est connecté, et non les pages ouvertes. Conservés pendant 90 jours.';

  @override
  String webSiteVisits(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count visites',
      one: '1 visite',
    );
    return '$_temp0';
  }

  @override
  String webSiteSeenRange(String first, String last) {
    return 'Du $first au $last';
  }

  @override
  String webSitesSummary(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count sites visités',
      one: '1 site visité',
      zero: 'Aucun site visité',
    );
    return '$_temp0';
  }

  @override
  String get showPassword => 'Afficher le mot de passe';

  @override
  String get hidePassword => 'Masquer le mot de passe';

  @override
  String get passwordMinHint => 'Au moins 12 caractères.';

  @override
  String get familyNameHelper => 'Les parents que vous invitez le verront.';

  @override
  String get errorNoConnection =>
      'Impossible d’atteindre OSRA. Vérifiez votre connexion Internet et réessayez.';

  @override
  String get errorCheckServerAddress =>
      'Si vous avez défini une adresse de serveur, vérifiez-la également.';

  @override
  String get errorServerUnavailable =>
      'OSRA ne répond pas pour le moment. Réessayez dans quelques minutes.';

  @override
  String get errorSomethingWentWrong => 'Une erreur s’est produite. Réessayez.';

  @override
  String get authSignInFailed => 'Une erreur s’est produite. Réessayez.';

  @override
  String get authMfaReenrollRequired =>
      'Votre vérification en deux étapes a été réinitialisée, mais le nouvel authentificateur n’est pas encore configuré. Touchez « Vous avez perdu votre authentificateur ? » et demandez à nouveau une réinitialisation.';

  @override
  String get familyInviteFailed =>
      'Impossible d’envoyer une invitation. Vérifiez l’e-mail et réessayez.';

  @override
  String get digestPrefsTimezonePickerTitle => 'Choisissez le fuseau horaire';

  @override
  String get digestPrefsTimezoneSearchHint =>
      'Recherche de ville ou de décalage (par exemple Dubaï, +4)';

  @override
  String get digestPrefsTimezoneEmpty =>
      'Pas de fuseaux horaires correspondants';

  @override
  String get alertDeviceRestartedTitle => 'Appareil redémarré';

  @override
  String get alertCategoryDeviceRestarted => 'Redémarrage de l’appareil';

  @override
  String alertAtTime(String time) {
    return 'à $time';
  }

  @override
  String alertYesterdayAtTime(String time) {
    return 'hier à $time';
  }

  @override
  String alertOnDateAtTime(String date, String time) {
    return 'le $date à $time';
  }

  @override
  String alertDetailSent(String when) {
    return 'Envoyé $when';
  }

  @override
  String alertDetailRecorded(String when) {
    return 'Enregistré par OSRA $when';
  }

  @override
  String alertDeviceRestartedBodyMinutes(
      String device, String when, int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: 'après $minutes minutes',
      one: 'après 1 minute',
      zero: 'en moins d’une minute',
    );
    return '$device a redémarré $when et est revenu en ligne $_temp0.';
  }

  @override
  String alertDeviceRestartedBodyHours(String device, String when, int hours) {
    String _temp0 = intl.Intl.pluralLogic(
      hours,
      locale: localeName,
      other: '$hours heures',
      one: '1 heure',
    );
    return '$device a redémarré $when et est revenu en ligne après environ $_temp0.';
  }

  @override
  String get alertTitleSocialConcern =>
      'Alerte de sécurité sur les réseaux sociaux';

  @override
  String get alertTitleGamingChat => 'Alerte de chat de jeu';

  @override
  String get alertCategorySocialConcern => 'Sécurité sur les réseaux sociaux';

  @override
  String get alertCategoryGamingChat => 'Chat de jeu';

  @override
  String socialAlertFlaggedInApp(String app) {
    return 'Signalé pour vérification dans $app';
  }

  @override
  String get socialAlertOpenActivity => 'Ouvrir l’activité sociale';

  @override
  String get socialAlertPreviewNoPermissionTitle =>
      'Prévisualisation non disponible pour votre compte';

  @override
  String get socialAlertPreviewNoPermissionBody =>
      'Demandez au propriétaire de la famille d’activer l’accès social pour afficher l’aperçu chiffré. Les détails des alertes et le guide de conversation restent disponibles ici.';

  @override
  String get socialAlertPreviewExpiredTitle => 'L’aperçu n’est plus disponible';

  @override
  String get socialAlertPreviewExpiredBody =>
      'L’aperçu chiffré a expiré ou n’a pas été stocké pour cette alerte. Les détails de l’alerte et le guide de conversation restent enregistrés ici.';

  @override
  String get socialAlertUnavailableTitle => 'Alerte non disponible';

  @override
  String get socialAlertUnavailableBody =>
      'Cette alerte est introuvable. Ouvrez Alertes pour consulter l’activité récente.';

  @override
  String get socialAlertViewAll => 'Toutes les alertes';

  @override
  String get locationUpdatedJustNow => 'Mis à jour à l’instant';

  @override
  String locationUpdatedMinutes(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Mis à jour il y a $count min',
      one: 'Mis à jour il y a 1 min',
    );
    return '$_temp0';
  }

  @override
  String locationUpdatedHours(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Mis à jour il y a $count heures',
      one: 'Mis à jour il y a 1 heure',
    );
    return '$_temp0';
  }

  @override
  String locationUpdatedDays(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Mis à jour il y a $count jours',
      one: 'Mis à jour il y a 1 jour',
    );
    return '$_temp0';
  }

  @override
  String get locationUpdatedUnknown => 'Heure de mise à jour inconnue';

  @override
  String get locationFindingAddress => 'Recherche de l’adresse…';

  @override
  String get locationAddressUnavailable => 'Adresse non disponible';

  @override
  String locationMapSemantics(String name) {
    return 'Carte indiquant la position de $name';
  }

  @override
  String get locationRecentre => 'Centrer sur la dernière position';

  @override
  String get undo => 'Annuler';

  @override
  String hoursShort(int hours) {
    return '$hours h';
  }

  @override
  String get appStateAllowed => 'Autorisé';

  @override
  String get appStateBlocked => 'Bloqué';

  @override
  String appStateLimit(String limit) {
    return 'Limite de $limit par jour';
  }

  @override
  String appAllowedSnack(String app) {
    return '$app autorisé';
  }

  @override
  String appLimitSnack(String app, String limit) {
    return '$app limité à $limit par jour';
  }

  @override
  String appsFilterAll(int count) {
    return 'Toutes ($count)';
  }

  @override
  String appsFilterBlocked(int count) {
    return 'Bloquées ($count)';
  }

  @override
  String appsFilterLimited(int count) {
    return 'Limites d’utilisation ($count)';
  }

  @override
  String get appsNoMatch => 'Aucune app ne correspond';

  @override
  String get appsSentToPhone => 'Envoyé au téléphone';

  @override
  String get appsNotYetOnIphone => 'Pas encore disponible sur iPhone';

  @override
  String iphoneAppDetailsTitle(String child) {
    return 'Les détails des applications restent sur l’iPhone de $child';
  }

  @override
  String iphoneAppDetailsBody(String child) {
    return 'Apple ne partage pas la liste des applications ni les minutes d’utilisation avec d’autres apps. Vous pouvez tout de même bloquer des applications et fixer des limites depuis l’iPhone de $child.';
  }

  @override
  String get iphoneAppDetailsHowItWorks => 'Comment ça marche';

  @override
  String screenTimeShownOnIphone(String child) {
    return 'Temps d’écran : affiché sur l’iPhone de $child';
  }

  @override
  String get iphoneHowItWorksTitle =>
      'Comment fonctionne le contrôle des applications sur iPhone';

  @override
  String iphoneHowItWorksStep1(String child) {
    return 'Ouvrez OSRA Kids sur l’iPhone de $child et regroupez les applications que vous souhaitez gérer.';
  }

  @override
  String get iphoneHowItWorksStep2 =>
      'Chaque groupe d’applications apparaît dans OSRA sur votre téléphone afin que vous puissiez le bloquer ou l’autoriser à tout moment.';

  @override
  String iphoneHowItWorksStep3(String child) {
    return 'Pour voir les minutes utilisées par application, ouvrez Réglages > Temps d’écran sur l’iPhone de $child.';
  }

  @override
  String get appAboutThisApp => 'À propos de cette application';

  @override
  String appBlockedNamedSnack(String app) {
    return '$app bloqué';
  }

  @override
  String get socialCheckMessagesIn => 'Vérifier les messages dans';

  @override
  String socialNotOnChildPhone(String child, int count) {
    return 'Pas sur le téléphone de $child ($count)';
  }

  @override
  String get socialChecking => 'Vérification';

  @override
  String get socialOff => 'Désactivé';

  @override
  String get socialCommentsAndChats => 'Commentaires et chats';

  @override
  String socialSearchedRow(String query) {
    return 'Recherche : « $query »';
  }

  @override
  String get socialNewAppsBanner =>
      'Vous pouvez maintenant choisir YouTube, Telegram, Reddit et Messenger aussi.';

  @override
  String get socialPrivacyLine =>
      'OSRA ne signale que les messages préoccupants et ne vous affiche jamais toutes les discussions.';

  @override
  String get socialInAppSearchTitle => 'Recherches dans d’autres applications';

  @override
  String get socialInAppSearchDesc =>
      'Vérifier les recherches dans des applications comme les jeux, la vidéo et les achats. Les applications de cartes, de banque, de santé et d’assistance ne sont jamais vérifiées.';

  @override
  String get selectAll => 'Tout sélectionner';

  @override
  String socialAlertCountTitle(int count, String app) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count messages préoccupants sur $app',
      one: '1 message préoccupant sur $app',
    );
    return '$_temp0';
  }

  @override
  String socialAlertFromContactOnly(String contact) {
    return 'De $contact';
  }

  @override
  String socialAlertLatestAt(String time) {
    return 'Dernier à $time';
  }

  @override
  String get socialAlertUnknownContact => 'un contact inconnu';

  @override
  String socialAlertMorePush(int count, String child, String app) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count autres messages préoccupants pour $child sur $app',
      one: '1 autre message préoccupant pour $child sur $app',
    );
    return '$_temp0';
  }

  @override
  String socialAlertNewSince(int count) {
    return '+$count depuis la dernière consultation';
  }

  @override
  String phoneSetupStepsLeftThisPhone(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count étapes restantes',
      one: '1 étape restante',
    );
    return 'Configuration de ce téléphone : $_temp0';
  }

  @override
  String get phoneSetupProtected => 'Ce téléphone est protégé.';

  @override
  String phoneSetupStepsLeft(String childName, int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count étapes restantes',
      one: '1 étape restante',
    );
    return 'Configuration du téléphone de $childName : $_temp0';
  }

  @override
  String get alertTitleSetupComplete => 'Le téléphone est protégé';

  @override
  String get alertTitleSetupIncomplete =>
      'Configuration du téléphone à vérifier';

  @override
  String alertBodySetupCompleted(String childName) {
    return 'Le téléphone de $childName est protégé.';
  }

  @override
  String alertBodySetupIncomplete(String childName, int count, String steps) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count étapes de configuration',
      one: '1 étape de configuration',
    );
    return 'Il reste $_temp0 sur le téléphone de $childName après 30 minutes$steps.';
  }

  @override
  String alertBodySetupIncompleteGeneric(String childName) {
    return 'La configuration du téléphone de $childName est encore incomplète après 30 minutes.';
  }

  @override
  String alertBodyDataCleared(String model) {
    return 'OSRA Kids a été réinstallé sur $model. Sa protection était désactivée jusqu’à ce qu’il soit associé à nouveau.';
  }

  @override
  String alertBodyAppUninstalled(String childName, String model) {
    return 'OSRA Kids a été désinstallé de l’appareil $model de $childName.';
  }

  @override
  String alertBodyLockScreenMissing(String model) {
    return 'OSRA ne peut pas afficher l’écran de verrouillage sur $model pour le moment et continue d’essayer. Une erreur peut aussi en être la cause. Veuillez vérifier l’ordinateur vous-même.';
  }

  @override
  String get alertBodyProtectionRemovedForUninstall =>
      'Le code parental a été utilisé pour désactiver la protection d’OSRA sur l’appareil de votre enfant, de sorte que l’application peut maintenant être désinstallée. Si vous ou un autre parent ne l’avez pas fait, vérifiez l’appareil.';

  @override
  String accessRequestTitle(String child, String app) {
    return '$child demande à utiliser $app';
  }

  @override
  String accessRequestBlockedTitle(String app, String child) {
    return '$app a été bloqué sur le téléphone de $child';
  }

  @override
  String accessRequestBody(String child) {
    return '$child a appuyé sur « Demander l’accès » sur l’écran de blocage.';
  }

  @override
  String accessRequestBlockedBody(String child) {
    return '$child a essayé de l’ouvrir. Aucune action requise.';
  }

  @override
  String get accessRequestAllow => 'Autoriser';

  @override
  String get accessRequestAllowing => 'Autorisation en cours…';

  @override
  String get accessRequestKeepBlocked => 'Maintenir le blocage';

  @override
  String accessRequestDisclosure(String app) {
    return '$app sera désormais autorisé. Les heures de coucher, d’école et de pause s’appliquent toujours.';
  }

  @override
  String accessRequestAllowFailed(String app) {
    return 'Impossible d’autoriser $app. Vérifiez votre connexion et réessayez.';
  }

  @override
  String accessRequestReadOnly(String owner) {
    return '$owner est la seule personne qui peut répondre à cette demande. Demandez-lui d’ouvrir OSRA.';
  }

  @override
  String accessRequestAllowedBy(String actor, String app, String timeSuffix) {
    return '$actor a autorisé $app$timeSuffix';
  }

  @override
  String accessRequestKeptBlockedBy(
      String actor, String app, String timeSuffix) {
    return '$actor a maintenu le blocage de $app$timeSuffix';
  }

  @override
  String accessRequestAllowedByYou(String app, String timeSuffix) {
    return 'Vous avez autorisé $app$timeSuffix';
  }

  @override
  String accessRequestKeptBlockedByYou(String app, String timeSuffix) {
    return 'Vous avez maintenu le blocage de $app$timeSuffix';
  }

  @override
  String get accessRequestHandled => 'Cette demande a été traitée';

  @override
  String accessRequestAllowedSnack(String app) {
    return 'Vous avez autorisé $app';
  }

  @override
  String accessRequestKeptBlockedSnack(String app) {
    return 'Vous avez maintenu le blocage de $app';
  }

  @override
  String accessRequestAllowLabel(String app) {
    return 'Autoriser $app';
  }

  @override
  String accessRequestKeepBlockedLabel(String app) {
    return 'Maintenir le blocage de $app';
  }

  @override
  String get alertsOffBannerBody =>
      'Les alertes sont désactivées. Vous ne serez pas averti des messages urgents.';

  @override
  String get alertsOffTurnOnAction => 'Activer les alertes';

  @override
  String pairP05Title(String child) {
    return 'Connectez le téléphone de $child';
  }

  @override
  String get pairP05TitleGeneric => 'Connectez le téléphone de votre enfant';

  @override
  String pairP05Subtitle(String child) {
    return 'Sur le téléphone de $child, installez OSRA Kids, puis scannez ceci.';
  }

  @override
  String get pairP05SubtitleGeneric =>
      'Installez OSRA Kids sur le téléphone de l’enfant, puis scannez ce code.';

  @override
  String get pairP05OrTypeCode => 'Ou tapez ce code';

  @override
  String pairP05ValidFor(String time) {
    return 'Valable pendant $time';
  }

  @override
  String get pairP05CodeExpired => 'Code expiré';

  @override
  String get pairP05NewCode => 'Nouveau code';

  @override
  String pairP05WaitingFor(String child) {
    return 'En attente du téléphone de $child…';
  }

  @override
  String get pairP05WaitingGeneric => 'En attente du téléphone de l’enfant…';

  @override
  String get pairP05Connected => 'Téléphone connecté.';

  @override
  String get pairP05SendInstallLink => 'Envoyer le lien d’installation';

  @override
  String get pairP05InstallLinkCopied =>
      'Lien d’installation copié pour le partage.';

  @override
  String get pairP05InstallShareText =>
      'Ouvrez ce lien sur l’appareil de l’enfant pour installer OSRA Kids.';

  @override
  String get pairP05SkipForNow => 'Ignorer pour le moment';

  @override
  String timeRequestTitle(String child, int minutes) {
    return '$child a demandé $minutes minutes de plus aujourd’hui';
  }

  @override
  String timeRequestTitleOnDate(String child, int minutes, String date) {
    return '$child a demandé $minutes minutes de plus le $date';
  }

  @override
  String extraScreenTimeForDate(String date) {
    return 'Temps d’écran supplémentaire pour le $date';
  }

  @override
  String get extraScreenTimeExpired =>
      'Demande de temps d’écran supplémentaire d’un jour précédent';

  @override
  String timeRequestExpiredOnDate(String date) {
    return 'Demande expirée — elle concernait le $date';
  }

  @override
  String get timeRequestExpired => 'Cette demande a expiré';

  @override
  String timeRequestGrant(String minutes) {
    return '+$minutes min';
  }

  @override
  String get timeRequestDecline => 'Pas aujourd’hui';

  @override
  String timeRequestGrantedBy(String actor, int minutes) {
    return '$actor a déjà donné $minutes minutes aujourd’hui';
  }

  @override
  String timeRequestGrantedByYou(int minutes) {
    return 'Vous avez déjà donné $minutes minutes aujourd’hui';
  }

  @override
  String timeRequestGrantedEarlierBy(String actor, int minutes) {
    return '$actor a accordé $minutes minutes';
  }

  @override
  String timeRequestGrantedEarlierByYou(int minutes) {
    return 'Vous avez accordé $minutes minutes';
  }

  @override
  String timeRequestDeclinedBy(String actor) {
    return '$actor a déjà refusé cette demande';
  }

  @override
  String get timeRequestDeclinedByYou => 'Vous avez déjà refusé cette demande';

  @override
  String timeRequestDecidedAt(String time) {
    return 'Décidé : $time';
  }

  @override
  String homeTimeRequestGrantedSnack(String child, int minutes) {
    return '$minutes minutes de plus accordées à $child';
  }

  @override
  String homeTimeRequestDeclinedSnack(String child) {
    return 'Demande de $child refusée';
  }

  @override
  String get alertExcerptLimit =>
      'Vous voyez un court extrait, pas toute la conversation.';

  @override
  String get p15CanBeWrong =>
      'Problème possible : les contrôles automatiques peuvent être erronés.';

  @override
  String get p15PreviewLoadFailed =>
      'Impossible de charger l’aperçu. Vérifiez votre connexion et réessayez.';

  @override
  String get p15ActionsHeader => 'Ce que vous pouvez faire';

  @override
  String p15TalkWithChild(String child) {
    return 'Parler avec $child';
  }

  @override
  String p15HelpChildBlockContact(String child, String contact) {
    return 'Aider $child à bloquer $contact';
  }

  @override
  String p15HelpBlockGuideBody(String child, String app, String contact) {
    return 'Asseyez-vous avec $child et ouvrez $app ensemble pour bloquer $contact et mettre ses messages en sourdine.';
  }

  @override
  String get p15AdjustLimits =>
      'Ajuster le temps d’écran et l’heure du coucher';

  @override
  String get p15ReviewAppRules => 'Revoir les règles des applications';

  @override
  String get p15IphoneNotYet => 'Pas encore disponible sur iPhone';

  @override
  String get p14LevelUrgent => 'Urgent';

  @override
  String get p14LevelCheckSoon => 'À vérifier rapidement';

  @override
  String get p14LevelInfo => 'Info';

  @override
  String get p14FilterAll => 'Tous';

  @override
  String p14GroupedCount(int count, String time) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count fois · la dernière à $time',
      one: '1 fois · la dernière à $time',
    );
    return '$_temp0';
  }

  @override
  String webCategoryNotBlockedOn(String device) {
    return 'Pas bloqué sur $device';
  }

  @override
  String webFilterIphoneCan(String device) {
    return 'Sur $device, OSRA ne peut bloquer que les sites pour adultes et ceux que vous ajoutez.';
  }

  @override
  String get webCategoryNotOnIphone => 'Pas sur iPhone';

  @override
  String webSitesFirstOnly(int count, String device) {
    final intl.NumberFormat countNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String countString = countNumberFormat.format(count);

    return 'Sur $device, seuls les $countString premiers sites de cette liste sont pris en compte.';
  }

  @override
  String get webFilterIphoneBrowsers =>
      'Sur iPhone, cela fonctionne dans Safari et d’autres navigateurs. SafeSearch et le mode restreint de YouTube ne sont pas encore disponibles sur iPhone.';

  @override
  String get p12NotBlockingYet => 'Blocage pas encore actif';

  @override
  String get p12IphoneBlockedSitesOnly =>
      'Sur iPhone, les sites que vous bloquez sont bloqués dans Safari et d’autres navigateurs. Les catégories et SafeSearch ne sont pas encore disponibles sur iPhone.';

  @override
  String get p12AllowSite => 'Autoriser le site';

  @override
  String get p12RecentlyBlocked => 'Bloqués récemment';

  @override
  String get p12BlockSiteTitle => 'Bloquer un site';

  @override
  String get p12AllowSiteTitle => 'Autoriser un site';

  @override
  String get privacyMenu => 'Confidentialité et données';

  @override
  String get privacyTitle => 'Confidentialité et données';

  @override
  String get privacyKeptHeader => 'Conservé, puis supprimé automatiquement';

  @override
  String get privacyFullDetails => 'Détails complets';

  @override
  String get privacyRowExcerpts => 'Extraits de messages signalés';

  @override
  String get privacyRowAlerts => 'Alertes';

  @override
  String get privacyRowLocation => 'Historique des positions';

  @override
  String get privacyRowStoredIn => 'Stocké en';

  @override
  String get privacyStorageFrankfurt =>
      'Union européenne (Francfort, Allemagne)';

  @override
  String get privacyStorageStockholm => 'Union européenne (Stockholm, Suède)';

  @override
  String get privacyStorageIreland => 'Union européenne (Irlande)';

  @override
  String reportWindowDays(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count jours',
      one: '1 jour',
    );
    return '$_temp0';
  }

  @override
  String privacyDays(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count jours',
      one: '1 jour',
    );
    return '$_temp0';
  }

  @override
  String privacyMonths(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count mois',
      one: '1 mois',
    );
    return '$_temp0';
  }

  @override
  String get privacyWhoCanSee => 'Qui peut voir les données';

  @override
  String get privacyWhoCanSeeDesc =>
      'Adultes dans la famille et ce que chacun peut voir';

  @override
  String get privacyManage => 'Gérer';

  @override
  String get privacyCopyTitle => 'Obtenir une copie de vos données familiales';

  @override
  String get privacyCopyDesc =>
      'Envoyez-nous un courriel à partir de l’adresse avec laquelle vous vous connectez. Nous répondons dans un délai d’un mois.';

  @override
  String get privacyCopyAction => 'Envoyer un e-mail';

  @override
  String get privacyConsentTitle => 'Consentement pour chaque enfant';

  @override
  String get privacyConsentDesc => 'Consulter ou retirer, enfant par enfant';

  @override
  String get privacyOpen => 'Ouvrir';

  @override
  String get privacyChooseChild => 'Choisissez un enfant';

  @override
  String get privacyNoChildren => 'Aucun enfant ajouté.';

  @override
  String get privacyDeleteFamilyTitle => 'Supprimer le compte familial';

  @override
  String get privacyDeleteFamilyDesc =>
      'Supprime toute la famille d’un coup, y compris les données de chaque enfant. Votre mot de passe vous sera demandé.';

  @override
  String get privacyDeleteSelfTitle => 'Supprimer mon compte';

  @override
  String get privacyDeleteSelfDesc =>
      'Supprime uniquement votre propre compte. Le compte familial reste actif.';

  @override
  String get privacyDeleteAction => 'Supprimer...';

  @override
  String get privacyLoadFailed =>
      'Impossible de charger ce qui est conservé. Vérifiez votre connexion et réessayez.';

  @override
  String get privacyLoadFailedServer =>
      'Impossible de charger ces informations pour le moment. Réessayez dans quelques instants.';

  @override
  String get privacyRetry => 'Réessayez';

  @override
  String get homeTabHome => 'Accueil';

  @override
  String get homeTabFamily => 'Parents';

  @override
  String get homeTabSettings => 'Paramètres';

  @override
  String get homeFilterAll => 'Tous';

  @override
  String get homeNeedsYou => 'Action requise';

  @override
  String homeSafetyAlertsToReview(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count alertes de sécurité à examiner',
      one: '1 alerte de sécurité à examiner',
    );
    return '$_temp0';
  }

  @override
  String homeDurationHoursMinutes(String hours, String minutes) {
    return '$hours $minutes';
  }

  @override
  String homeRecordedOfLimit(String used, String limit) {
    return 'Enregistré : $used · Limite : $limit';
  }

  @override
  String homeRecordedOnly(Object used) {
    return 'Enregistré : $used';
  }

  @override
  String homeLimitOnly(Object limit) {
    return 'Limite : $limit';
  }

  @override
  String homeRecordedNoLimit(Object used) {
    return 'Enregistré : $used · Pas de limite aujourd’hui';
  }

  @override
  String get homeNoLimitToday => 'Pas de limite aujourd’hui';

  @override
  String get homeRecordedUnavailable =>
      'Le temps enregistré aujourd’hui n’est pas encore disponible.';

  @override
  String get homeNoDailyLimitSet => 'Aucune limite quotidienne définie';

  @override
  String get homeLimitUnavailable => 'Limite indisponible pour le moment';

  @override
  String homeTimeLeft(String duration) {
    return 'Il reste $duration';
  }

  @override
  String homeOfLimit(String limit) {
    return 'sur $limit';
  }

  @override
  String get homeSeenJustNow => 'Vu à l’instant';

  @override
  String homeSeenAgo(String duration) {
    return 'Vu il y a $duration';
  }

  @override
  String homeOfflineFor(String duration) {
    return 'Hors ligne depuis $duration';
  }

  @override
  String get homeStateAtSchool => 'À l’école';

  @override
  String get homeStateBedtime => 'Heure du coucher';

  @override
  String get homeStateFreeTime => 'Temps libre';

  @override
  String get homeStateHomework => 'Devoirs';

  @override
  String get homeStatePaused => 'En pause';

  @override
  String homeBatteryPct(String pct) {
    return 'Batterie $pct';
  }

  @override
  String get homeBonusPlus15 => '+15 min';

  @override
  String get homeBonusPlus30 => '+30 min';

  @override
  String get homeBonusPlus1h => '+1 h';

  @override
  String get homeBonusPlus2h => '+2 h';

  @override
  String get homeBonusRestOfToday => 'Reste de la journée';

  @override
  String get homeBonusRestOfTodayGranted =>
      'Aucune limite pour le reste de la journée.';

  @override
  String get homePauseInternet => 'Suspendre l’accès à Internet';

  @override
  String get homeResumeInternet => 'Rétablir l’accès à Internet';

  @override
  String get homeLockAllDevices => 'Verrouiller';

  @override
  String get homeUnlockAllDevices => 'Déverrouiller';

  @override
  String get homeNotYetAvailable => 'Pas encore disponible';

  @override
  String get homeNotYetOnIphone => 'Pas encore disponible sur iPhone';

  @override
  String get homeIosExtraTimeNotYet =>
      'Le temps supplémentaire n’est pas encore disponible sur iPhone.';

  @override
  String get homeIosAutoLiftNote =>
      'Sur iPhone, le verrouillage et la mise en pause prennent fin automatiquement après 24 heures. Verrouillez de nouveau l’appareil si vous en avez besoin plus longtemps.';

  @override
  String get homeKeepBlocked => 'Maintenir bloqué';

  @override
  String get homeNotToday => 'Pas aujourd’hui';

  @override
  String homeTimeRequestTitle(String child, int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: '$child a demandé $minutes minutes de temps d’écran en plus',
      one: '$child a demandé 1 minute de temps d’écran en plus',
    );
    return '$_temp0';
  }

  @override
  String homeAccessRequestTitle(String child, String app) {
    return '$child a demandé à ouvrir $app';
  }

  @override
  String get homeSentToPhone => 'Envoyé au téléphone';

  @override
  String homeSendingBonusSnack(String duration) {
    return 'Ajout de $duration pour aujourd’hui';
  }

  @override
  String get homeExampleBadge => 'Exemple';

  @override
  String get p01WelcomeSubtitle =>
      'Une vision plus claire de la journée numérique de votre famille';

  @override
  String get p01ExampleBadge => 'Exemple';

  @override
  String get p01NoAdsLine =>
      'Sans publicité. Les données de votre famille ne sont jamais vendues.';

  @override
  String get p01PreviewScreenTimeValue => '1 h 20 min restant';

  @override
  String get p01PreviewBedtimeValue => '21:30 → 07:00';

  @override
  String get p01PreviewAppsValue => '2 bloquées';

  @override
  String get p01PreviewLocationValue => 'À l’école';

  @override
  String appsFilterAllowed(Object count) {
    return 'Autorisées ($count)';
  }

  @override
  String appsLimitSheetTitle(Object app) {
    return 'Limite quotidienne pour $app';
  }

  @override
  String get appsNoLimit => 'Pas de limite';

  @override
  String get appsIphoneNoAppList =>
      'L’iPhone n’envoie pas encore sa liste d’applications.';

  @override
  String get p14DayToday => 'Aujourd’hui';

  @override
  String get p14DayYesterday => 'Hier';

  @override
  String get locationP13AllChildren => 'Tous';

  @override
  String get locationP13Refresh => 'Actualiser';

  @override
  String get locationP13Refreshing => 'Vérification...';

  @override
  String get locationP13Directions => 'Itinéraire';

  @override
  String get locationP13EarlierToday => 'Plus tôt aujourd’hui';

  @override
  String get locationP13EarlierTodayEmpty =>
      'Aucun lieu n’a été enregistré aujourd’hui.';

  @override
  String get locationP13SavedPlacesTitle => 'Lieux sauvegardés';

  @override
  String get locationP13AddPlace => 'Ajouter un lieu';

  @override
  String get locationP13AlertsEnterLeave => 'Alertes d’arrivée et de départ';

  @override
  String get locationP13AlertsEnterOnly => 'Alerte d’arrivée';

  @override
  String get locationP13AlertsLeaveOnly => 'Alerte de départ';

  @override
  String get locationP13AlertsOff => 'Alertes désactivées';

  @override
  String get locationP13NoLocationYet =>
      'Aucune position enregistrée pour le moment.';

  @override
  String get locationP13RingNotYetOnIphone =>
      'Pas encore disponible sur iPhone';

  @override
  String locationP13RadiusMeters(String meters) {
    return 'Rayon de $meters m';
  }

  @override
  String hoursMinutesShort(int hours, int minutes) {
    return '$hours h $minutes min';
  }

  @override
  String get insightsNoDailyLimit => 'Pas de limite quotidienne';

  @override
  String insightsBonusIncluded(String minutes) {
    return '+$minutes bonus';
  }

  @override
  String insightsRingUsedOfLimit(String used, String limit) {
    return '$used sur $limit';
  }

  @override
  String insightsRingOverLimit(String minutes) {
    return 'Dépassé de $minutes';
  }

  @override
  String insightsRingLeft(String minutes) {
    return 'Il reste $minutes';
  }

  @override
  String get insightsRecordedScreenTime => 'Temps d’écran enregistré';

  @override
  String get insightsRecordedMayBeIncomplete =>
      'Le temps enregistré peut être incomplet ou changer par la suite.';

  @override
  String insightsRingRecordedOnly(String used) {
    return 'Enregistré : $used';
  }

  @override
  String insightsRingLimitOnly(String limit) {
    return 'Limite : $limit';
  }

  @override
  String get insightsAttributedToApps => 'Temps attribué aux apps';

  @override
  String get insightsAttributedCenterCaption => 'Sur les apps';

  @override
  String get insightsAppTimesMayDiffer =>
      'Le temps attribué aux applications peut être supérieur ou inférieur au total enregistré.';

  @override
  String get insightsAppBreakdownUnavailable =>
      'Détail par application indisponible pour cette période';

  @override
  String insightsBreakdownHeaderA11y(String basis, String total) {
    return '$basis : $total';
  }

  @override
  String insightsAppShareA11y(String app, String amount, int pct) {
    return '$app, $amount, $pct pour cent';
  }

  @override
  String insightsTrendRecordedPeakAndAvg(String peak, String avg) {
    return 'Temps enregistré · Max. $peak · Moyenne $avg par jour';
  }

  @override
  String get insightsTrendDayList => 'Temps enregistré par jour';

  @override
  String insightsTrendDayPointA11y(String date, String amount) {
    return '$date, temps enregistré : $amount';
  }

  @override
  String get insightsCategoriesTitle => 'Temps par catégorie';

  @override
  String get insightsAllCategories => 'Toutes';

  @override
  String get insightsCategorySocial => 'Social';

  @override
  String get insightsCategoryVideo => 'Vidéo & audio';

  @override
  String get insightsCategoryGames => 'Jeux';

  @override
  String get insightsCategoryBrowsing => 'Navigation';

  @override
  String get insightsCategoryLearning => 'Apprentissage';

  @override
  String get insightsCategoryCommunication => 'Messagerie';

  @override
  String get insightsCategoryOther => 'Autres';

  @override
  String get insightsAppsTitle => 'Apps';

  @override
  String get insightsSortTime => 'Par durée';

  @override
  String get insightsSortCategory => 'Par catégorie';

  @override
  String get insightsTrendTitle => 'Tendance quotidienne';

  @override
  String get insightsTrendLimitLine => 'Limite quotidienne';

  @override
  String insightsTrendPeakAndAvg(String peak, String avg) {
    return 'Max. $peak · Moyenne $avg par jour';
  }

  @override
  String get insightsTimelineTitle => 'Chronologie d’activité';

  @override
  String get insightsTimelineEmpty =>
      'Aucune activité récente pendant cette période';

  @override
  String insightsTimelineShowAll(int count) {
    return 'Tout afficher ($count)';
  }

  @override
  String get insightsTimelineShowLess => 'Afficher moins';

  @override
  String get insightsTimelineBlockedSite => 'Site bloqué';

  @override
  String get insightsTimelineVisitedSite => 'Site visité';

  @override
  String get insightsTimelineSocialConcern => 'Message à vérifier';

  @override
  String get insightsTimelineCall => 'Appel téléphonique';

  @override
  String get insightsTimelineSms => 'SMS';

  @override
  String get insightsTimelineLocked => 'Appareil verrouillé';

  @override
  String insightsSharePercent(int pct) {
    return '$pct%';
  }

  @override
  String get registerCheckInbox =>
      'Vérifiez votre boîte de réception pour continuer.';

  @override
  String get verifyEmailTitle => 'Confirmez votre e-mail';

  @override
  String verifyEmailBody(String email) {
    return 'Nous avons envoyé un lien à $email. Ouvrez-le pour terminer la configuration d’OSRA. Vous pouvez l’ouvrir sur n’importe quel appareil.';
  }

  @override
  String get verifyEmailCheckButton => 'J’ai confirmé';

  @override
  String get verifyEmailNotYet =>
      'Pas encore confirmé. Ouvrez d’abord le lien dans l’e-mail, puis réessayez.';

  @override
  String get verifyEmailCheckFailed =>
      'Impossible de vérifier la confirmation de votre e-mail. Réessayez.';

  @override
  String get verifyEmailResend => 'Envoyer un nouveau lien';

  @override
  String get verifyEmailResent =>
      'Si l’e-mail n’est pas arrivé, un nouveau lien est en route. Vérifiez aussi votre dossier spam.';

  @override
  String get verifyEmailResendFailed =>
      'Impossible d’envoyer le lien. Vérifiez votre connexion et réessayez.';

  @override
  String verifyEmailSendFailed(String email) {
    return 'Nous n’avons pas pu envoyer l’e-mail à $email. Réessayez dans quelques minutes.';
  }

  @override
  String get phoneSectionTitle => 'Codes par SMS';

  @override
  String get phoneSectionBody =>
      'Recevez un code de connexion à 6 chiffres par SMS. Si vous avez également configuré une application d’authentification, OSRA demande son code à la place.';

  @override
  String get phoneStatusNone => 'Aucun numéro de téléphone ajouté';

  @override
  String phoneStatusVerified(String masked) {
    return 'Numéro se terminant par $masked';
  }

  @override
  String get smsStatusOn => 'Les codes par SMS sont activés';

  @override
  String get smsStatusOff => 'Les codes par SMS sont désactivés';

  @override
  String get phoneAddButton => 'Ajouter un numéro de téléphone';

  @override
  String get phoneChangeButton => 'Changer le numéro de téléphone';

  @override
  String get smsTurnOnButton => 'Activer les codes par SMS';

  @override
  String get smsTurnOffButton => 'Désactiver les codes par SMS';

  @override
  String get smsSignOutNote =>
      'Activer ou désactiver des codes, ou changer votre numéro, vous déconnecte sur tous les appareils, y compris celui-ci.';

  @override
  String get phoneStatusLoadFailed =>
      'Impossible de charger les paramètres de votre numéro de téléphone. Réessayez.';

  @override
  String get phoneVerifyTitle => 'Vérifiez votre numéro de téléphone';

  @override
  String get phoneChangeTitle => 'Modifier votre numéro de téléphone';

  @override
  String phoneNumberHelper(String example) {
    return 'Incluez l’indicatif pays, par exemple $example.';
  }

  @override
  String get phoneSendCode => 'Envoyer le code';

  @override
  String phoneCodeSent(String masked) {
    return 'Nous avons envoyé un code à 6 chiffres au numéro se terminant par $masked.';
  }

  @override
  String get phoneCodeLabel => 'Code';

  @override
  String get phoneConfirmButton => 'Confirmer';

  @override
  String get phoneResend => 'Envoyer un nouveau code';

  @override
  String phoneVerifiedDone(String masked) {
    return 'Le numéro se terminant par $masked est vérifié.';
  }

  @override
  String get smsLoginTitle => 'Saisissez le code reçu par SMS';

  @override
  String smsLoginBody(String masked) {
    return 'Nous avons envoyé un code à 6 chiffres au numéro se terminant par $masked. Il expire dans 5 minutes.';
  }

  @override
  String get smsLoginVerify => 'Vérifiez et connectez-vous';

  @override
  String get smsLoginCantGetCode =>
      'Vous ne recevez pas le code ? Utilisez un code de récupération';

  @override
  String get smsLoginStartOver => 'Recommencer';

  @override
  String get securitySignedOutNotice =>
      'Vos paramètres de connexion ont changé ; vous avez donc été déconnecté sur tous vos appareils. Veuillez vous reconnecter.';

  @override
  String phoneErrInvalidNumber(String example) {
    return 'Saisissez le numéro complet avec l’indicatif du pays, par exemple $example.';
  }

  @override
  String get phoneErrCountry =>
      'Les codes par SMS ne sont pas encore disponibles pour les numéros de ce pays.';

  @override
  String get phoneErrAuthenticatorNeeded =>
      'Entrez le code actuel de votre application d’authentification pour confirmer que c’est vous.';

  @override
  String get phoneErrCooldown =>
      'Nous venons d’envoyer un code. Attendez une minute avant d’en demander un autre.';

  @override
  String get phoneErrDailyLimit =>
      'Vous avez demandé trop de codes aujourd’hui. Réessayez demain, ou utilisez un code de récupération.';

  @override
  String get phoneErrSmsUnavailable =>
      'Nous ne pouvons pas envoyer de SMS pour le moment. Réessayez dans quelques minutes.';

  @override
  String get phoneErrSmsDisabled =>
      'Les codes par SMS sont désactivés pour le moment.';

  @override
  String get phoneErrDeliveryFailed =>
      'Nous n’avons pas pu envoyer de SMS à ce numéro. Vérifiez-le et réessayez.';

  @override
  String get phoneErrWrongCode =>
      'Ce code n’est pas correct. Vérifiez le SMS et réessayez.';

  @override
  String get phoneErrExpired => 'Ce code a expiré. Demandez-en un nouveau.';

  @override
  String get phoneErrTooManyWrong =>
      'Trop de codes erronés. Demandez un nouveau code, ou utilisez un code de récupération.';

  @override
  String get phoneErrNotVerified =>
      'Ajoutez et confirmez d’abord un numéro de téléphone.';

  @override
  String get smsErrUnavailableAtLogin =>
      'Nous n’avons pas pu envoyer de code sur votre téléphone. Utilisez un code de récupération ou réinitialisez la vérification en deux étapes.';

  @override
  String get smsErrUseAuthenticator =>
      'Utilisez le code de votre application d’authentification pour vous connecter.';

  @override
  String get socialContextBeforeLabel => 'Messages antérieurs';

  @override
  String get socialContextFlaggedLabel => 'Message signalé';

  @override
  String get socialContextAfterLabel => 'Messages ultérieurs';

  @override
  String get socialContextDirectionInbound => 'Reçu';

  @override
  String get socialContextDirectionOutbound => 'Envoyé';

  @override
  String socialAlertSentToContact(String contact) {
    return 'Envoyé à $contact';
  }

  @override
  String socialAlertChatWithContact(String contact) {
    return 'Avec $contact';
  }

  @override
  String get socialContextDirectionUnknown => 'Expéditeur non confirmé';

  @override
  String get chatNameUncertainTitle => 'Nom de la conversation incertain';

  @override
  String get chatNameUncertainBody =>
      'Nous n’avons pas pu déterminer avec certitude de quelle conversation provient ce message. Si le message vous inquiète, parlez-en avec votre enfant et regardez son téléphone ensemble.';

  @override
  String get chatNameUncertainButton => 'Compris';

  @override
  String deleteChildButton(String child) {
    return 'Retirer $child d’OSRA';
  }

  @override
  String deleteChildTitle(String child) {
    return 'Supprimer $child ?';
  }

  @override
  String deleteChildBody(String child) {
    return 'Cela supprime définitivement les règles, les alertes, l’historique d’activité et des positions de $child, et dissocie ses téléphones. Ces téléphones ne seront plus protégés. Cette action est irréversible.';
  }

  @override
  String get deleteChildConfirm => 'Supprimer définitivement';

  @override
  String get deleteChildWrongProof =>
      'Ce mot de passe ou code n’est pas correct. Rien n’a été supprimé.';

  @override
  String get deleteChildRateLimited =>
      'Trop de tentatives. Attendez quelques minutes et réessayez. Rien n’a été supprimé.';

  @override
  String deleteChildFailed(String child) {
    return 'Nous n’avons pas pu confirmer si $child a été supprimé. Vérifiez votre liste de famille avant d’essayer à nouveau.';
  }

  @override
  String deleteChildDone(String child) {
    return '$child a été retiré. Ses téléphones ne sont plus protégés.';
  }

  @override
  String get alertCategoryChildDeleted => 'Enfant retiré';

  @override
  String alertTitleChildDeleted(String child) {
    return '$child a été supprimé';
  }

  @override
  String alertBodyChildDeleted(String who, String child) {
    return '$who a retiré $child de votre famille sur OSRA. Les données de $child ont été supprimées et ses téléphones ne sont plus protégés. S’il s’agit d’une erreur, $who peut ajouter $child de nouveau et associer ses téléphones.';
  }

  @override
  String alertBodyChildDeletedNoName(String who) {
    return '$who a retiré un enfant de votre famille sur OSRA. Les données de cet enfant ont été supprimées et ses appareils ne sont plus protégés. Votre liste familiale indique qui y figure encore. S’il s’agit d’une erreur, $who peut ajouter cet enfant de nouveau et associer ses appareils.';
  }

  @override
  String get alertTitleLocationDisabled => 'Localisation désactivée';

  @override
  String get alertBodyLocationDisabled =>
      'Les services de localisation ont été désactivés sur cet appareil. Les autres applications sont bloquées jusqu’à ce que la localisation soit réactivée.';

  @override
  String get alertTitleLocationRestored => 'Localisation réactivée';

  @override
  String get alertBodyLocationRestored =>
      'La localisation est de nouveau activée sur cet appareil. L’utilisation normale a repris.';

  @override
  String get alertTitleAccessibilityRestored => 'Accessibilité réactivée';

  @override
  String get alertBodyAccessibilityRestored =>
      'L’accessibilité est de nouveau activée sur cet appareil. La protection a repris.';

  @override
  String commandRefusedLocationServicesDisabled(String command, String device) {
    return '$command n’a pas pu s’exécuter car la localisation est désactivée sur $device. Activez la localisation dans les paramètres de l’appareil et réessayez.';
  }

  @override
  String get homeAddPhoneTitle => 'Ajoutez votre numéro de téléphone';

  @override
  String get homeAddPhoneBody =>
      'Ajoutez un numéro de téléphone vérifié afin que votre enfant puisse vous joindre lorsqu’il appuie sur Appeler un parent.';

  @override
  String get alertMarkReviewed => 'Marquer comme examinée';

  @override
  String get alertMarkAllReviewed => 'Tout marquer comme examiné';

  @override
  String get alertReviewed => 'Examinée';

  @override
  String durationMinutes(int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: '$minutes minutes',
      one: '1 minute',
      zero: '0 minute',
    );
    return '$_temp0';
  }

  @override
  String durationHours(int hours) {
    String _temp0 = intl.Intl.pluralLogic(
      hours,
      locale: localeName,
      other: '$hours heures',
      one: '1 heure',
    );
    return '$_temp0';
  }

  @override
  String durationHoursMinutes(int hours, int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      hours,
      locale: localeName,
      other: '$hours heures',
      one: '1 heure',
    );
    String _temp1 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: '$minutes minutes',
      one: '1 minute',
    );
    return '$_temp0 et $_temp1';
  }

  @override
  String dailyLimitDuration(String duration) {
    return 'Limite quotidienne de $duration';
  }

  @override
  String weekendLimitDuration(String duration) {
    return 'Limite week-end de $duration';
  }

  @override
  String screenTimeTodayBadge(String day, String limitName, String duration) {
    return 'Aujourd’hui ($day) : limite « $limitName », $duration';
  }

  @override
  String screenTimeDaysRange(String firstDay, String lastDay) {
    return '$firstDay–$lastDay';
  }

  @override
  String screenTimeNotTodayNote(String days, String otherLimit) {
    return 'Cette limite s’applique ($days). Aujourd’hui, c’est la limite « $otherLimit » qui s’applique.';
  }

  @override
  String get screenTimeAlsoChangeToday =>
      'Changer la limite d’aujourd’hui aussi';

  @override
  String screenTimeTodayChanged(String duration) {
    return 'La limite d’aujourd’hui est maintenant $duration.';
  }

  @override
  String get screenTimeTodayChip => 'Aujourd’hui';

  @override
  String get screenTimeLimitDaily => 'Quotidienne';

  @override
  String get screenTimeLimitWeekend => 'Week-end';

  @override
  String alertBodySearchFlagged(String engine) {
    return 'Une recherche inquiétante a été faite sur $engine.';
  }

  @override
  String get alertBodySearchFlaggedInApp =>
      'Une recherche inquiétante a été faite dans une application.';

  @override
  String get alertBodySearchFlaggedGoogleApp =>
      'Une recherche inquiétante a été faite dans l’application Google.';

  @override
  String get alertBodySearchFlaggedBrowser =>
      'Une recherche inquiétante a été faite dans le navigateur.';

  @override
  String get searchSourceGoogleApp => 'Application Google';

  @override
  String get searchSourceInApp => 'Recherche dans l’application';

  @override
  String get searchSourceBrowser => 'Navigateur';

  @override
  String get searchAlertSearchedLabel => 'Terme recherché';

  @override
  String searchAlertMoreSearches(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count autres recherches pendant cette période',
      one: '1 autre recherche pendant cette période',
    );
    return '$_temp0';
  }

  @override
  String get searchAlertWordsUnavailable =>
      'Les mots de recherche ne sont plus disponibles.';

  @override
  String scheduleOverlapSchool(String days) {
    return 'Cet horaire chevauche les heures d’école ($days). Modifiez l’un des deux.';
  }

  @override
  String get weekdayAllDays => 'tous les jours';

  @override
  String get notifyLevelsTitle => 'Notifications';

  @override
  String get notifyLevelsRowLabel => 'Notifications d’alerte';

  @override
  String get notifyLevelsIntro =>
      'Choisissez comment ce téléphone vous informe sur chaque type d’alerte. Chaque alerte est toujours enregistrée dans Alertes, quel que soit votre choix.';

  @override
  String get notifyLevelsGroupSafety => 'Sécurité';

  @override
  String get notifyLevelsGroupActivity => 'Activité';

  @override
  String get notifyLevelAlert => 'Son';

  @override
  String get notifyLevelQuiet => 'Silencieux';

  @override
  String get notifyLevelAlertHint => 'Avec le son, sur l’écran de verrouillage';

  @override
  String get notifyLevelQuietHint =>
      'Aucun son ; toujours dans vos notifications';

  @override
  String get notifyLevelAppOnlyHint =>
      'Pas de notification. Affiché dans Alertes uniquement';

  @override
  String get notifyLevelLocked =>
      'Toujours activé, pour la sécurité de votre enfant';

  @override
  String notifyLevelsOffConfirmTitle(String category) {
    return 'Désactiver les notifications pour $category ?';
  }

  @override
  String get notifyLevelsOffConfirmBody =>
      'Vous ne recevrez pas de notification pour ces alertes. Elles apparaîtront toujours dans Alertes.';

  @override
  String get notifyLevelsOffConfirm => 'Désactiver';

  @override
  String get notifyLevelsLoadFailed =>
      'Impossible de charger les paramètres de notification. Vérifiez votre connexion et réessayez.';

  @override
  String get notifyLevelsSummaryDefault => 'Toutes activées';

  @override
  String get notifyLevelsSummaryCustom => 'Personnalisé';

  @override
  String notifyLevelsQuietConfirmTitle(String category) {
    return 'Rendre $category silencieux ?';
  }

  @override
  String get notifyLevelsQuietConfirmBody =>
      'Ces alertes arriveront sans son, donc vous ne les remarquerez peut-être pas tout de suite. Elles apparaîtront toujours dans Alertes.';

  @override
  String get notifyLevelsQuietConfirm => 'Rendre silencieux';

  @override
  String get notifyLevelsFamilyMuted =>
      'Les notifications push sont désactivées pour toute la famille dans les préférences de résumé. Seules les alertes SOS et de protection atteignent ce téléphone jusqu’à ce qu’elles soient réactivées.';

  @override
  String get notifyLevelsNoAlertAccess =>
      'Votre rôle dans cette famille n’inclut pas les alertes, de sorte que ce téléphone ne reçoit aucune notification d’alerte. Le propriétaire de la famille peut changer cela.';

  @override
  String get alertTitleAgentUpdated =>
      'OSRA Kids a été mis à jour sur un téléphone';

  @override
  String get alertTitleDeviceSilent => 'Un appareil ne répond plus';

  @override
  String get alertTitleProtectionOff => 'La protection OSRA a été désactivée';

  @override
  String get alertTitleAdminRemoved =>
      'La protection contre la désinstallation a été désactivée';

  @override
  String get alertTitleRemovalAttempt =>
      'Quelqu’un a tenté de retirer la protection';

  @override
  String get alertTitlePinLocked => 'Trop de codes PIN parental incorrects';

  @override
  String get alertTitleFilterOff => 'Le filtre web a été déconnecté';

  @override
  String get alertTitleFilterBypassed => 'Le filtre web a été contourné';

  @override
  String get alertTitleOverlayRevoked =>
      'L’autorisation de l’écran de blocage a été retirée';

  @override
  String alertBodyDeviceRestarted(String model) {
    return '$model a redémarré.';
  }

  @override
  String get alertBodyWebThreat =>
      'Cet appareil a essayé de se connecter à un site bloqué, et OSRA l’en a empêché. Cela peut se produire en arrière-plan, même si personne n’a ouvert la page.';

  @override
  String alertBodyWebThreatNamed(String site) {
    return 'Cet appareil a essayé de se connecter à $site, et OSRA l’en a empêché. Cela peut se produire en arrière-plan, même si personne n’a ouvert la page.';
  }

  @override
  String get alertBodyAppBlocked =>
      'Votre enfant a essayé d’ouvrir une application bloquée.';

  @override
  String get alertBodyScreenTimeExceeded =>
      'Votre enfant a atteint sa limite de temps d’écran.';

  @override
  String get alertBodyGeofenceGeneric =>
      'La position de votre enfant a changé près d’un lieu enregistré.';

  @override
  String get alertBodySos =>
      'Votre enfant a envoyé une alerte SOS. Ouvrez OSRA pour vérifier que tout va bien.';

  @override
  String get alertBodyAiConcern =>
      'Un contenu préoccupant a été détecté. Ouvrez OSRA pour le consulter.';

  @override
  String get alertBodyCyberbullying =>
      'Un cas potentiel de cyberharcèlement a été détecté. Ouvrez OSRA pour le consulter.';

  @override
  String get alertBodySelfHarm =>
      'Un risque potentiel d’automutilation a été détecté. Ouvrez OSRA pour le consulter.';

  @override
  String get alertBodyGrooming =>
      'Un risque potentiel de sollicitation malveillante a été détecté. Ouvrez OSRA pour le consulter.';

  @override
  String get alertBodyTamper =>
      'La protection OSRA nécessite votre attention. Ouvrez OSRA pour voir ce qui s’est passé.';

  @override
  String get alertBodyAgentUpdated =>
      'OSRA Kids a été mis à jour sur un téléphone.';

  @override
  String alertBodyAgentUpdatedVersioned(String build) {
    return 'OSRA Kids a été mis à jour vers la version $build sur un téléphone.';
  }

  @override
  String alertBodyDeviceReplaced(String newModel) {
    return '$newModel a été reconnecté à OSRA et son ancienne entrée a été supprimée. Si ce n’est pas vous, vérifiez les appareils de votre enfant.';
  }

  @override
  String get alertBodyVpnDetected =>
      'Un VPN susceptible de contourner la protection OSRA a été détecté.';

  @override
  String alertBodyAppFirstUsed(String app, String child) {
    return 'L’application $app a été ouverte pour la première fois sur le téléphone de $child.';
  }

  @override
  String get alertBodyAppFirstUsedNoName =>
      'Une nouvelle application a été ouverte pour la première fois sur le téléphone de votre enfant.';

  @override
  String alertBodyAppInstalled(String app, String child) {
    return 'L’application $app a été installée sur le téléphone de $child.';
  }

  @override
  String get alertBodyInstallNoName =>
      'Une nouvelle application a été installée sur le téléphone de votre enfant.';

  @override
  String get alertBodyUnknownContact =>
      'Votre enfant a été contacté par une personne inconnue.';

  @override
  String get alertBodyRingGeneric =>
      'Une mise à jour concerne la sonnerie du téléphone.';

  @override
  String get alertBodyGeneric => 'Ouvrez OSRA pour consulter cette alerte.';

  @override
  String get alertOnlyInEnglish =>
      'Cette alerte n’est pas encore disponible dans votre langue ; elle s’affiche donc en anglais. Une mise à jour de l’application OSRA pourrait changer cela.';

  @override
  String alertBodyDeviceSilent(String model, int minutes) {
    return '$model n’a pas envoyé de nouvelles depuis $minutes minutes.';
  }

  @override
  String alertBodyGeofenceEnter(String label) {
    return 'Votre enfant est arrivé à $label.';
  }

  @override
  String alertBodyGeofenceExit(String label) {
    return 'Votre enfant a quitté $label.';
  }

  @override
  String alertCrossingWasAt(String time) {
    return 'C’était à $time.';
  }

  @override
  String alertCrossingWasOn(String date, String time) {
    return 'C’était le $date à $time.';
  }

  @override
  String alertBodySocialConcern(String app) {
    return 'Un problème de sécurité a été détecté dans $app.';
  }

  @override
  String get alertBodyYouTubeFlagged =>
      'Une vidéo YouTube signalée a été regardée.';

  @override
  String get phoneWhatsAppIntro =>
      'Nous enverrons un code à 6 chiffres à ce numéro sur WhatsApp.';

  @override
  String phoneWhatsAppCodeSent(String masked) {
    return 'Nous avons envoyé un code à 6 chiffres sur WhatsApp au numéro se terminant par $masked.';
  }

  @override
  String phoneResendIn(int seconds) {
    return 'Envoyer un nouveau code dans $seconds s';
  }

  @override
  String get phoneWhatsAppFallback =>
      'Vous ne le recevez pas ? Réessayez plus tard.';

  @override
  String get whatsappLoginTitle => 'Saisissez le code reçu sur WhatsApp';

  @override
  String whatsappLoginBody(String masked) {
    return 'Nous avons envoyé un code à 6 chiffres sur WhatsApp au numéro se terminant par $masked. Il expire dans 5 minutes.';
  }

  @override
  String get whatsappSectionTitle => 'Codes WhatsApp';

  @override
  String get whatsappSectionBody =>
      'Recevez un code de connexion à 6 chiffres sur WhatsApp. Si vous utilisez aussi une application d\'authentification, OSRA vous demande son code à la place.';

  @override
  String get whatsappStatusOn => 'Les codes WhatsApp sont activés';

  @override
  String get whatsappStatusOff => 'Les codes WhatsApp sont désactivés';

  @override
  String get whatsappTurnOnButton => 'Activer les codes WhatsApp';

  @override
  String get whatsappTurnOffButton => 'Désactiver les codes WhatsApp';

  @override
  String get whatsappErrCountry =>
      'Les codes WhatsApp ne sont pas encore disponibles pour les numéros de ce pays.';

  @override
  String get whatsappErrUnavailable =>
      'Impossible d\'envoyer des codes WhatsApp pour le moment. Réessayez dans quelques minutes.';

  @override
  String get whatsappErrDisabled =>
      'Les codes WhatsApp sont désactivés pour le moment.';

  @override
  String get whatsappErrDeliveryFailed =>
      'Impossible d\'envoyer un code WhatsApp à ce numéro. Vérifiez-le et réessayez.';

  @override
  String get whatsappErrWrongCode =>
      'Ce code est incorrect. Vérifiez WhatsApp et réessayez.';

  @override
  String get alertCategoryUpdateDeclined => 'Mise à jour OSRA Kids';

  @override
  String get alertTitleUpdateDeclined => 'Mise à jour OSRA Kids non installée';

  @override
  String get alertTitleUpdateOverdue =>
      'OSRA Kids utilise une ancienne version';

  @override
  String alertBodyUpdateDeclined(String childName) {
    return '$childName n’a pas installé la mise à jour d’OSRA Kids. Son téléphone reste sur l’ancienne version jusqu’à son installation.';
  }

  @override
  String alertBodyUpdateOverdue(String childName) {
    return 'Le téléphone de $childName utilise une ancienne version d’OSRA Kids. La protection reste active entre-temps.';
  }

  @override
  String alertTitleUpdateBlocked(String child) {
    return 'Mise à jour d’OSRA Kids nécessaire sur le téléphone de $child';
  }

  @override
  String get alertTitleUpdateBlockedGeneric =>
      'Mise à jour d’OSRA Kids nécessaire sur le téléphone de votre enfant';

  @override
  String get alertBodyUpdateBlocked =>
      'Le téléphone n’a pas pu mettre à jour OSRA Kids automatiquement. Ouvrez OSRA Kids sur ce téléphone et suivez les instructions de mise à jour.';

  @override
  String alertBodyUpdateBlockedVersioned(String build) {
    return 'Le téléphone n’a pas pu installer tout seul la version $build d’OSRA Kids. Ouvrez OSRA Kids sur ce téléphone et appuyez sur « Continuer l’installation ».';
  }

  @override
  String get alertBodyUpdateNotificationsBlocked =>
      'Les notifications d’OSRA Kids sont désactivées sur ce téléphone. Ouvrez OSRA Kids sur cet appareil pour poursuivre la mise à jour.';

  @override
  String alertBodyUpdateNotificationsBlockedVersioned(String build) {
    return 'Les notifications d’OSRA Kids sont désactivées sur ce téléphone : la version $build est donc en attente. Ouvrez OSRA Kids sur cet appareil et appuyez sur « Continuer l’installation ».';
  }

  @override
  String get alertBodyUpdateVerificationRefused =>
      'Android a bloqué la mise à jour d’OSRA Kids lors de la vérification. Ouvrez OSRA Kids sur ce téléphone pour vérifier la mise à jour.';

  @override
  String get playProtectPairingCardTitle => 'Si Google Play Protect s’affiche';

  @override
  String get playProtectPairingCardBody =>
      'Google vérifie les applications installées hors du Play Store. OSRA Kids est sûr ; appuyez sur « Installer quand même » lors de l’installation ou des mises à jour.';

  @override
  String playProtectUpdateWaitingTitle(String childName) {
    return 'Une mise à jour est à confirmer sur le téléphone de $childName';
  }

  @override
  String get playProtectUpdateGuideBody =>
      'Google vérifie les applications installées hors du Play Store. OSRA Kids est sûr ; appuyez sur « Installer quand même ».';

  @override
  String playProtectCurrentVersion(String version) {
    return 'Installée : #$version';
  }

  @override
  String playProtectReadyVersion(String version) {
    return 'Prête : #$version';
  }

  @override
  String get playProtectStepScan =>
      'Google Play Protect analyse la mise à jour';

  @override
  String get playProtectStepInstallAnyway =>
      'Appuyez sur « Installer quand même »';

  @override
  String get playProtectStepDone => 'La mise à jour se termine automatiquement';

  @override
  String get playProtectAnimScan => 'Analyse Play Protect';

  @override
  String get playProtectAnimInstallAnyway => 'Installer quand même';

  @override
  String get playProtectAnimDone => 'Mis à jour';

  @override
  String get alertTitleUnlockedByParentPin =>
      'Déverrouillé avec le code parental';

  @override
  String alertBodyUnlockedByParentPin(String device) {
    return '$device a été déverrouillé avec le code parental. Si aucun parent ne l’a fait, changez le code.';
  }

  @override
  String get alertTitleParentPinSet => 'Un code parental a été défini';

  @override
  String alertBodyParentPinSet(String childName) {
    return 'Un code parental a été défini dans OSRA Kids sur le téléphone de $childName. Si aucun parent ne l’a fait, changez le code.';
  }

  @override
  String get alertTitleUnpairedByParentPin => 'Téléphone déconnecté';

  @override
  String alertBodyUnpairedByParentPin(String childName) {
    return 'Le téléphone de $childName a été déconnecté. Le verrouillage, la sonnerie et les alertes ne l’atteindront plus tant que vous ne l’aurez pas reconnecté.';
  }

  @override
  String socialAppSecondCopy(String app) {
    return '$app (deuxième copie)';
  }

  @override
  String get setupRoutineTitle => 'Routine quotidienne';

  @override
  String setupRoutineBody(String child) {
    return 'Choisissez ce qui s’applique à $child. Vous pourrez modifier ces réglages à tout moment.';
  }

  @override
  String get setupRoutineDailyLimit => 'Temps d’écran quotidien';

  @override
  String get setupRoutineSkip => 'Passer pour le moment';

  @override
  String setupRoutineCardTitle(String child) {
    return 'Configurer la routine de $child';
  }

  @override
  String get setupRoutineCardBody =>
      'Aucune limite de temps d’écran, d’heure du coucher ni d’heures d’école pour l’instant.';

  @override
  String get setupRoutineCardAction => 'Configurer';

  @override
  String get consentDeclaredByParent => 'Déclaré par le parent';

  @override
  String get screenTimeOpenDesc =>
      'Limites, temps supplémentaire et utilisation du jour';

  @override
  String get stAddTimeHeader => 'Ajouter du temps · aujourd’hui uniquement';

  @override
  String get stEveryWeekHeader => 'Chaque semaine';

  @override
  String stHoursMinutes(String hours, String minutes) {
    return '$hours $minutes';
  }

  @override
  String get stIphoneNotYet =>
      'Pas encore disponible sur iPhone : le temps utilisé et les limites quotidiennes fonctionnent uniquement sur les téléphones Android.';

  @override
  String stLeftToday(String left) {
    return 'Il reste $left aujourd’hui';
  }

  @override
  String stLess(String label) {
    return 'Moins de temps ($label)';
  }

  @override
  String get stLoadFailed => 'Impossible de charger le temps d’écran.';

  @override
  String stMore(String label) {
    return 'Plus de temps ($label)';
  }

  @override
  String get stNeverCounted => 'Toujours autorisées';

  @override
  String stNeverCountedCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count applications sont toujours autorisées',
      one: '1 application est toujours autorisée',
    );
    return '$_temp0';
  }

  @override
  String get stNeverCountedNone =>
      'Aucune application n’est toujours autorisée pour le moment';

  @override
  String get stNoLimit => 'Aucune limite';

  @override
  String get stNoLimitSet => 'Aucune limite quotidienne définie';

  @override
  String get stNoUseYet =>
      'Aucune utilisation d’application signalée aujourd’hui';

  @override
  String stOverLimit(String over) {
    return '$over au-delà de la limite du jour';
  }

  @override
  String get stRestOfTodayHint =>
      'L’heure du coucher et les applications bloquées continuent de s’appliquer.';

  @override
  String get stRestOfTodayHold =>
      'Suppression de la limite pour le reste de la journée';

  @override
  String get stRestOfTodayLabel =>
      'Supprimer la limite de temps d’écran pour le reste de la journée';

  @override
  String get stSameAsSchoolDays => 'Identique aux jours d’école';

  @override
  String get stSaveFailed => 'Impossible d’enregistrer la limite.';

  @override
  String get stSaved =>
      'Enregistré. Le téléphone appliquera ce réglage dès sa prochaine connexion.';

  @override
  String get stSchoolDays => 'Jours d’école';

  @override
  String stUsedOf(String used, String limit) {
    return 'Temps utilisé : $used sur $limit';
  }

  @override
  String stUsedToday(String used) {
    return 'Temps utilisé aujourd’hui : $used';
  }

  @override
  String get stView => 'Afficher';

  @override
  String get stWeekend => 'Week-end';

  @override
  String get stWhereTimeWent => 'Répartition du temps aujourd’hui';

  @override
  String get aboutDeviceMenu => 'À propos de cet appareil';

  @override
  String get aboutDeviceRowApp => 'Application OSRA';

  @override
  String get aboutDeviceRowVersion => 'Version';

  @override
  String get aboutDeviceRowEdition => 'Édition';

  @override
  String get aboutDeviceEditionFull => 'Complète';

  @override
  String get aboutDeviceEditionStore => 'Store';

  @override
  String get aboutDeviceRowSystem => 'Système';

  @override
  String aboutDeviceAppUpdated(String date) {
    return 'Application mise à jour le $date';
  }

  @override
  String get aboutDeviceNotReported =>
      'Pas encore communiqué. L’information s’affichera à la prochaine connexion de cet appareil.';

  @override
  String get aboutDeviceAppKids => 'OSRA Kids';

  @override
  String get alertTitleNotificationsOff =>
      'Les notifications d’OSRA Kids sont désactivées';

  @override
  String get alertBodyNotificationsOff =>
      'OSRA Kids ne peut pas afficher sa notification sur le téléphone de votre enfant, car ses notifications sont désactivées. Sur ce téléphone, ouvrez OSRA Kids et réactivez-les.';

  @override
  String get alertTitlePreciseLocationOff => 'Position exacte désactivée';

  @override
  String alertBodyPreciseLocationOff(String childName) {
    return 'Le téléphone de $childName ne partage désormais qu’une position approximative. Vous risquez de ne pas recevoir d’alertes lorsque $childName arrive ou part. Sur ce téléphone, activez la position exacte pour OSRA Kids.';
  }

  @override
  String get alertTitleBatteryExemptionLost =>
      'Paramètre de batterie à vérifier';

  @override
  String get alertBodyBatteryExemptionLost =>
      'Ce téléphone ne laisse pas OSRA Kids fonctionner en arrière-plan : la protection peut s’arrêter. Sur le téléphone, ouvrez OSRA Kids et réglez la batterie sur « Aucune restriction ».';

  @override
  String get alertBodyBatteryExemptionLostSteps =>
      'OSRA Kids ne peut pas rester actif en arrière-plan sur ce téléphone : la protection peut s’arrêter. Sur le téléphone, ouvrez OSRA Kids, touchez « Terminer la configuration » et saisissez votre code parental. L’app vous montre les étapes.';

  @override
  String get alertTitleBatterySettingOpened =>
      'Le réglage de batterie d’OSRA a été ouvert';

  @override
  String get alertBodyBatterySettingOpened =>
      'Le code parental a été utilisé sur l’appareil de votre enfant pour modifier le réglage de batterie d’OSRA. L’administrateur de l’appareil, qui empêche la suppression d’OSRA, est désactivé jusqu’à la dernière étape. Si ni vous ni un autre parent ne l’avez fait, vérifiez l’appareil.';

  @override
  String get alertBodyBatterySettingOpenedAdminOn =>
      'Le code parental a été utilisé sur l’appareil de votre enfant pour modifier le réglage de batterie d’OSRA. L’administrateur de l’appareil est de nouveau activé. Si ni vous ni un autre parent ne l’avez fait, vérifiez l’appareil.';

  @override
  String get alertTitlePermissionMissing => 'Une autorisation est manquante';

  @override
  String alertBodyPermissionMissing(String childName, String steps) {
    return 'OSRA a besoin de ceci sur le téléphone de $childName : $steps. Ouvrez OSRA Kids sur ce téléphone pour l’autoriser.';
  }

  @override
  String get alertTitlePhoneBlockedScreen =>
      'Le téléphone a bloqué un écran d’OSRA';

  @override
  String get alertBodyPhoneBlockedScreen =>
      'Le téléphone de votre enfant a empêché un écran d’OSRA de s’ouvrir ; OSRA a donc couvert l’écran d’une autre façon. Sur ce téléphone, ouvrez les paramètres d’OSRA Kids et autorisez « Afficher les fenêtres pop-up en cours d’exécution en arrière-plan ».';

  @override
  String get alertTitleDeviceReplaced => 'Un appareil a été reconnecté';

  @override
  String get alertTitleComputerPartNotStarted =>
      'Une partie d’OSRA n’a pas pu démarrer sur l’ordinateur';

  @override
  String get alertBodyComputerPartNotStarted =>
      'Une partie d’OSRA n’a pas pu démarrer sur l’ordinateur. Si un verrouillage ou une limite est actif et que cela continue, OSRA verrouillera l’ordinateur pour qu’il reste protégé.';

  @override
  String get alertTitleComputerLocked => 'OSRA a verrouillé l’ordinateur';

  @override
  String get alertBodyComputerLocked =>
      'Une partie d’OSRA s’est arrêtée sur l’ordinateur alors qu’un verrouillage ou une limite était actif ; OSRA a donc verrouillé l’ordinateur. Cela peut arriver tout seul ou si quelqu’un l’a fermée.';

  @override
  String get alertTitleRestrictionNotSaved =>
      'Un verrouillage ou une limite n’a pas pu être enregistré sur l’ordinateur';

  @override
  String get alertBodyRestrictionNotSaved =>
      'OSRA n’a pas pu enregistrer le verrouillage ou la limite en cours sur l’ordinateur. Ce verrouillage ou cette limite s’applique toujours, et OSRA continue d’essayer de l’enregistrer.';

  @override
  String get changePasswordMenu => 'Modifier le mot de passe';

  @override
  String get cpIntro =>
      'La modification de votre mot de passe vous déconnecte de tous les autres appareils. Ce téléphone reste connecté.';

  @override
  String get cpCurrent => 'Mot de passe actuel';

  @override
  String get cpNew => 'Nouveau mot de passe';

  @override
  String get cpNewHint => 'Utilisez au moins 12 caractères.';

  @override
  String get cpConfirm => 'Saisissez à nouveau le nouveau mot de passe';

  @override
  String get cpCode =>
      'Code de l’application d’authentification ou code de récupération';

  @override
  String get cpCodeHint =>
      'La vérification en deux étapes est activée, un code est donc aussi nécessaire.';

  @override
  String get cpBusy => 'Modification…';

  @override
  String get cpMismatch =>
      'Les deux nouveaux mots de passe ne correspondent pas.';

  @override
  String get cpWrongCurrent => 'Votre mot de passe actuel est incorrect.';

  @override
  String get cpCodeNeeded =>
      'Saisissez un code actuel de votre application d’authentification ou un code de récupération non utilisé.';

  @override
  String get cpSame => 'Choisissez un mot de passe différent de l’actuel.';

  @override
  String get cpRateLimited =>
      'Trop de tentatives. Patientez quelques minutes, puis réessayez.';

  @override
  String get cpFailed =>
      'Votre mot de passe n’a pas été modifié. Vérifiez votre connexion et réessayez.';

  @override
  String get cpDone =>
      'Mot de passe modifié. Vos autres appareils sont déconnectés.';

  @override
  String get cpRecoveryCodeNeeded =>
      'Vos codes de connexion sont envoyés à votre numéro de téléphone, et aucun code n’est envoyé pour une modification du mot de passe. Saisissez l’un de vos codes de récupération. S’il ne vous en reste plus, ouvrez Vérification en deux étapes et créez d’abord de nouveaux codes de récupération.';

  @override
  String get coachSectionHeading => 'Comment en parler avec votre enfant';

  @override
  String get helpEmergencyUnknown =>
      'appelez le numéro d’urgence de votre pays';

  @override
  String helpEmergencyWithNumber(String dial) {
    return 'appelez les secours au $dial';
  }

  @override
  String get helpCrisisUnknown => 'appelez la ligne d’écoute de votre pays';

  @override
  String helpCrisisWithNumber(String dial) {
    return 'appelez la ligne d’écoute au $dial';
  }

  @override
  String get helpChildProtectionUnknown =>
      'contactez le service de protection de l’enfance de votre pays';

  @override
  String helpChildProtectionWithNumber(String dial) {
    return 'appelez la ligne de protection de l’enfance au $dial';
  }

  @override
  String get helpStepQaCrisis => 'puis choisissez l’option 4';

  @override
  String get helpHoursOpen24h => '(ouvert 24h/24)';

  @override
  String get helpHoursAeCrisis =>
      '(ouvert tous les jours 08:00–20:00 ; pendant le ramadan 12:00–00:00)';

  @override
  String get helpHoursSaChildProtection =>
      '(ouvert tous les jours 07:00–23:00)';

  @override
  String get helpHoursSaCrisis => '(ouvert 08:00–20:00 ; samedi 13:00–20:00)';

  @override
  String get helpHoursQaCrisis => '(ouvert du samedi au jeudi 08:00–18:00)';

  @override
  String get helpHoursJoChildProtection =>
      '(ouvert du dimanche au jeudi 08:00–20:00, vendredi et samedi 09:00–17:00)';

  @override
  String get helpHoursGbChildProtection =>
      '(ouvert du lundi au vendredi 10:00–16:00)';

  @override
  String get coachSelfHarmTitle => 'Si votre enfant risque de se faire du mal';

  @override
  String coachSelfHarmBody(String crisis, String emergency) {
    return 'Prenez chaque signe au sérieux — évoquer l’automutilation sert rarement « juste à attirer l’attention ». Restez calme, choisissez un moment tranquille et demandez directement : « Est-ce que tu penses à te faire du mal ? » Poser la question ouvertement ne fait pas naître l’idée ; cela montre à votre enfant qu’il peut vous parler. Croyez-le, prenez ses émotions au sérieux et faites appel à un professionnel de santé mentale dès que possible. En cas de crise, $crisis. En cas de danger immédiat, $emergency.';
  }

  @override
  String get coachSelfHarmTip1 =>
      'Restez calme et choisissez un moment tranquille, en privé.';

  @override
  String get coachSelfHarmTip2 =>
      'Posez la question directement — les questions ouvertes encouragent la sincérité.';

  @override
  String get coachSelfHarmTip3 =>
      'Écoutez sans juger ni minimiser ce qu’il ressent.';

  @override
  String coachSelfHarmTip4(String emergency) {
    return 'En cas de danger immédiat, restez avec votre enfant et $emergency.';
  }

  @override
  String get coachSelfHarmTip5 =>
      'Consultez un conseiller ou un médecin dans les jours qui suivent, pas dans plusieurs semaines.';

  @override
  String get coachGroomingTitle =>
      'Lorsqu’un adulte cherche peut-être à manipuler votre enfant';

  @override
  String coachGroomingBody(String childProtection, String emergency) {
    return 'Les prédateurs en ligne gagnent la confiance peu à peu : compliments, cadeaux, « blagues », puis secrets et passage sur des messageries privées. Votre enfant est victime, jamais coupable — ne lui reprochez pas ce contact. Conservez les preuves : faites des captures d’écran et ne supprimez pas la conversation. Signalez et bloquez le compte ; en cas de menaces ou de demandes à caractère sexuel, $childProtection ou contactez la police. En cas de danger immédiat, $emergency.';
  }

  @override
  String get coachGroomingTip1 =>
      'Rassurez votre enfant : « Tu n’as rien fait de mal — je suis content que tu m’en parles. »';

  @override
  String get coachGroomingTip2 =>
      'Enregistrez des captures d’écran ; ne supprimez pas les échanges et ne bloquez pas avant d’avoir gardé les preuves.';

  @override
  String get coachGroomingTip3 =>
      'Signalez le compte sur la plateforme puis bloquez-le.';

  @override
  String get coachGroomingTip4 =>
      'Soyez attentif aux secrets, aux cadeaux et aux demandes de passer sur des applications privées.';

  @override
  String coachGroomingTip5(String childProtection, String emergency) {
    return 'En cas de demandes à caractère sexuel ou de menaces, $childProtection ou contactez la police. En cas de danger immédiat, $emergency.';
  }

  @override
  String get coachCyberbullyingTitle =>
      'Si votre enfant subit du cyberharcèlement';

  @override
  String get coachCyberbullyingBody =>
      'Écoutez d’abord. Confisquer le téléphone en première réaction punit l’enfant et ferme le dialogue — le harcèlement n’est pas sa faute. Laissez-le tout raconter, notez les faits avec les dates et les captures d’écran, puis bloquez et signalez l’auteur ensemble. Si des camarades de classe sont impliqués, contactez l’école ; les menaces répétées doivent être signalées à la plateforme et, si elles sont graves, à la police.';

  @override
  String get coachCyberbullyingTip1 =>
      'Écoutez sans interrompre ; remerciez-le de vous en avoir parlé.';

  @override
  String get coachCyberbullyingTip2 =>
      'Ne retirez pas son appareil en premier lieu — cela l’isole davantage.';

  @override
  String get coachCyberbullyingTip3 =>
      'Documentez tout : captures d’écran, dates, noms d’utilisateur.';

  @override
  String get coachCyberbullyingTip4 =>
      'Bloquez et signalez l’auteur sur la plateforme.';

  @override
  String get coachCyberbullyingTip5 =>
      'Informez l’école lorsque des camarades de classe sont concernés.';

  @override
  String get coachCyberbullyingOutboundTitle =>
      'Si votre enfant a envoyé un message blessant';

  @override
  String get coachCyberbullyingOutboundBody =>
      'Commencez par poser des questions, pas par accuser. Hors contexte, un message peut paraître pire qu’il ne l’est : une blague entre amis, une réaction après avoir été blessé, ou une vraie méchanceté. Lisez la conversation ensemble et laissez votre enfant expliquer ce qui s’est passé avant. Si les mots visaient à blesser, dites clairement que ce n’est pas acceptable, aidez-le à comprendre ce que l’autre a pu ressentir et convenez comment réparer : s’excuser, supprimer le message ou prendre du recul par rapport au groupe. Retirer le téléphone en premier lieu apprend à cacher, pas à être bienveillant.';

  @override
  String get coachCyberbullyingOutboundTip1 =>
      'Choisissez un moment calme et privé ; ne le confrontez pas devant d’autres personnes.';

  @override
  String get coachCyberbullyingOutboundTip2 =>
      'Demandez ce qui s’est passé avant le message et écoutez toute l’histoire.';

  @override
  String get coachCyberbullyingOutboundTip3 =>
      'Nommez le comportement, pas l’enfant : « ce message était blessant », pas « tu es un harceleur ».';

  @override
  String get coachCyberbullyingOutboundTip4 =>
      'Aidez-le à réparer : s’excuser, supprimer le message ou quitter le groupe quelque temps.';

  @override
  String get coachCyberbullyingOutboundTip5 =>
      'Si cela se répète ou implique des camarades de classe, parlez-en à l’école.';

  @override
  String get coachCyberbullyingUnknownTitle =>
      'Un message blessant dans une conversation de votre enfant';

  @override
  String get coachCyberbullyingUnknownBody =>
      'OSRA n’a pas pu confirmer qui a écrit ce message : ne faites donc pas de supposition. Ouvrez la conversation avec votre enfant et demandez ce qui s’est passé. Si votre enfant l’a reçu, écoutez d’abord et rappelez-lui que ce n’est pas sa faute ; gardez des captures d’écran, puis bloquez et signalez ensemble. Si votre enfant l’a écrit, demandez ce qui y a mené, dites clairement que les mots blessants ne sont pas acceptables et aidez-le à réparer. Dans tous les cas, restez calme : retirer le téléphone en premier lieu ferme le dialogue.';

  @override
  String get coachCyberbullyingUnknownTip1 =>
      'Regardez la conversation ensemble avant de décider quoi que ce soit.';

  @override
  String get coachCyberbullyingUnknownTip2 =>
      'Posez des questions ouvertes : « Qu’est-ce qui se passait ici ? »';

  @override
  String get coachCyberbullyingUnknownTip3 =>
      'S’il l’a reçu : écoutez, gardez des captures d’écran, puis bloquez et signalez.';

  @override
  String get coachCyberbullyingUnknownTip4 =>
      'S’il l’a envoyé : nommez le comportement, pas l’enfant, et aidez-le à réparer.';

  @override
  String get coachCyberbullyingUnknownTip5 =>
      'Informez l’école lorsque des camarades de classe sont concernés.';

  @override
  String get coachSexualContentTitle =>
      'Parler des contenus à caractère sexuel';

  @override
  String get coachSexualContentBody =>
      'Répondez avec sincérité et de façon adaptée à son âge — les enfants qui trouvent des réponses à la maison interrogent moins Internet. Abordez le sujet sous l’angle de la sécurité, pas de la honte : son corps, son intimité et ne jamais envoyer d’images de soi. S’il a reçu quelque chose d’indésirable, restez calme et concentrez-vous sur l’expéditeur et le blocage, pas sur une punition pour l’avoir vu.';

  @override
  String get coachSexualContentTip1 =>
      'Utilisez des mots justes et calmes — la honte réduit les enfants au silence.';

  @override
  String get coachSexualContentTip2 =>
      'Expliquez qu’on ne doit jamais envoyer ni demander d’images intimes.';

  @override
  String get coachSexualContentTip3 =>
      'Convenez qu’il peut toujours vous montrer un message étrange sans craindre d’être grondé.';

  @override
  String get coachSexualContentTip4 =>
      'Vérifiez ensemble les réglages de confidentialité et bloquez les inconnus.';

  @override
  String get coachViolenceTitle =>
      'Si votre enfant voit ou partage des contenus violents';

  @override
  String get coachViolenceBody =>
      'Restez curieux, pas en colère. Demandez ce qu’il a vu et ce qu’il a ressenti ; regarder des contenus violents de façon répétée ou avec excitation est un signal à comprendre, pas seulement à bloquer. Expliquez la différence entre fiction et mal réel, posez des repères clairs et parlez-en à l’école si des camarades ou des bagarres sont concernés.';

  @override
  String get coachViolenceTip1 => 'Demandez ce qu’il a vu avant de réagir.';

  @override
  String get coachViolenceTip2 =>
      'Mettez des mots sur les émotions — peur, excitation, curiosité.';

  @override
  String get coachViolenceTip3 =>
      'Fixez des règles claires sur le partage de contenus violents.';

  @override
  String get coachViolenceTip4 =>
      'Prévenez l’école si d’autres enfants sont impliqués.';

  @override
  String get coachHateSpeechTitle =>
      'Lorsque votre enfant rencontre des propos haineux';

  @override
  String get coachHateSpeechBody =>
      'Faites des insultes et des mèmes haineux un moment d’échange, quelle que soit la cible. Demandez ce que ces mots signifient selon lui et qui ils blessent, puis expliquez simplement les valeurs de votre famille. Les enfants répètent souvent ce qui fait rire en ligne — félicitez-le lorsqu’il prend du recul et vérifiez les communautés qu’il fréquente.';

  @override
  String get coachHateSpeechTip1 =>
      'Demandez d’abord ce que ces mots signifient pour lui.';

  @override
  String get coachHateSpeechTip2 =>
      'Expliquez l’impact : de vraies personnes sont blessées par ces « blagues ».';

  @override
  String get coachHateSpeechTip3 =>
      'Rappelez les valeurs de votre famille simplement et avec constance.';

  @override
  String get coachHateSpeechTip4 =>
      'Passez en revue les groupes et les chaînes qu’il suit.';

  @override
  String get coachSocialConcernTitle =>
      'Un message inquiétant — comment réagir';

  @override
  String get coachSocialConcernBody =>
      'Commencez par la curiosité, pas par l’accusation. Choisissez un moment calme, mentionnez ce qui vous a alerté sans le citer mot pour mot, et posez des questions ouvertes : « Comment connais-tu cette personne ? » Des échanges courts et réguliers fonctionnent mieux qu’une grande confrontation.';

  @override
  String get coachSocialConcernTip1 =>
      'Choisissez un moment calme, jamais sous le coup de l’émotion.';

  @override
  String get coachSocialConcernTip2 =>
      'Décrivez ce que vous avez remarqué plutôt que de juger ses amis.';

  @override
  String get coachSocialConcernTip3 =>
      'Posez des questions ouvertes et laissez-le aller au bout.';

  @override
  String get coachSocialConcernTip4 =>
      'Prenez des nouvelles régulièrement — plusieurs petits échanges valent mieux qu’un grand discours.';

  @override
  String get coachScreenTimeTitle =>
      'Définir ensemble les limites de temps d’écran';

  @override
  String get coachScreenTimeBody =>
      'Présentez les limites comme une coopération, pas comme une punition : elles protègent le sommeil, les devoirs et les moments en famille, sans juger les applications que votre enfant aime. Fixez les règles ensemble, notez-les et montrez l’exemple. Lorsque la limite approche, proposez un choix (« devoirs d’abord, puis jeux ? ») plutôt qu’une coupure brutale, et utilisez les minutes bonus comme encouragement, pas comme monnaie d’échange.';

  @override
  String get coachScreenTimeTip1 =>
      'Fixez les limites avec votre enfant, pas seulement pour lui.';

  @override
  String get coachScreenTimeTip2 =>
      'Expliquez le pourquoi : sommeil, école, humeur, vie de famille.';

  @override
  String get coachScreenTimeTip3 =>
      'Prévenez avant la fin du temps — les coupures brusques créent des tensions.';

  @override
  String get coachScreenTimeTip4 =>
      'Montrez de bonnes habitudes avec votre propre usage des écrans.';

  @override
  String get coachScreenTimeTip5 =>
      'Revoyez les limites ensemble toutes les quelques semaines.';

  @override
  String get coachGamingChatTitle =>
      'Rester en sécurité dans les chats de jeux';

  @override
  String get coachGamingChatBody =>
      'Le jeu vidéo est social — les coéquipiers deviennent vite des « amis », et tous ne sont pas des enfants. Rappelez les mêmes règles que partout en ligne : aucune donnée personnelle, pas de passage sur des messageries privées avec des inconnus et méfiance envers quiconque offre des cadeaux ou des codes de triche. Jouez parfois ensemble ; partager une partie maintient le dialogue ouvert.';

  @override
  String get coachGamingChatTip1 =>
      'Demandez avec qui il joue et comment ils se sont rencontrés.';

  @override
  String get coachGamingChatTip2 =>
      'Convenez d’une règle : jamais de vrai nom, d’adresse, d’école ni de photo dans le chat.';

  @override
  String get coachGamingChatTip3 =>
      'Considérez les offres de cadeaux et les liens de triche comme des signaux d’alerte.';

  @override
  String get coachGamingChatTip4 =>
      'Faites une partie avec lui de temps en temps.';

  @override
  String get coachDefaultTitle => 'Une première conversation calme';

  @override
  String get coachDefaultBody =>
      'Quel que soit l’objet de l’alerte, la première conversation donne le ton. Restez calme, dites franchement que vous veillez sur lui et posez des questions ouvertes sur ce qu’il ressent et ce qui s’est passé. L’objectif est un enfant qui vous parle — pas un enfant qui cache mieux les choses.';

  @override
  String get coachDefaultTip1 =>
      'Respirez profondément avant de commencer — le calme est contagieux.';

  @override
  String get coachDefaultTip2 =>
      'Expliquez pourquoi vous tenez à sa sécurité, pas seulement la règle.';

  @override
  String get coachDefaultTip3 =>
      'Posez des questions ouvertes : que s’est-il passé, comment te sens-tu ?';

  @override
  String get coachDefaultTip4 =>
      'Terminez par un plan sur lequel vous vous mettez d’accord ensemble.';

  @override
  String languageAlwaysOn(String name) {
    return 'Langue toujours activée : $name.';
  }

  @override
  String get p01PreviewChild1Name => 'Layla';

  @override
  String get p01PreviewChild1Initial => 'L';

  @override
  String get p01PreviewChild2Name => 'Omar';

  @override
  String get p01PreviewChild2Initial => 'O';

  @override
  String get p01PreviewChild3Name => 'Maya';

  @override
  String get p01PreviewChild3Initial => 'M';

  @override
  String get p01PreviewChild4Name => 'Zaïd';

  @override
  String get p01PreviewChild4Initial => 'Z';

  @override
  String get notificationChannelAlertsName => 'Alertes OSRA';

  @override
  String get notificationChannelAlertsDesc =>
      'Alertes de verrouillage, de temps d’écran et de sécurité de votre famille';

  @override
  String get notificationChannelQuietName => 'Alertes silencieuses OSRA';

  @override
  String get notificationChannelQuietDesc =>
      'Alertes que vous avez choisi de recevoir en silence';

  @override
  String get privacyCopyEmailSubject => 'Demande de copie des données';

  @override
  String get tzCityUtc => 'UTC';

  @override
  String get tzCityDubai => 'Dubaï';

  @override
  String get tzCityRiyadh => 'Riyad';

  @override
  String get tzCityKuwait => 'Koweït';

  @override
  String get tzCityDoha => 'Doha';

  @override
  String get tzCityManama => 'Manama';

  @override
  String get tzCityMuscat => 'Mascate';

  @override
  String get tzCityAmman => 'Amman';

  @override
  String get tzCityCairo => 'Le Caire';

  @override
  String get tzCityLondon => 'Londres';

  @override
  String get tzCityBerlin => 'Berlin';

  @override
  String get tzCityParis => 'Paris';

  @override
  String get tzCityIstanbul => 'Istanbul';

  @override
  String get tzCityKarachi => 'Karachi';

  @override
  String get tzCityMumbai => 'Mumbai';

  @override
  String get tzCityJakarta => 'Jakarta';

  @override
  String get tzCityKualaLumpur => 'Kuala Lumpur';

  @override
  String get tzCitySingapore => 'Singapour';

  @override
  String get tzCityTokyo => 'Tokyo';

  @override
  String get tzCityNewYork => 'New York';

  @override
  String get tzCityChicago => 'Chicago';

  @override
  String get tzCityLosAngeles => 'Los Angeles';

  @override
  String get tzCityBuenosAires => 'Buenos Aires';

  @override
  String socialAlertContentCountTitle(int count, String app) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Contenu préoccupant sur $app',
      one: 'Contenu préoccupant sur $app',
    );
    return '$_temp0';
  }

  @override
  String socialAlertMoreContentPush(int count, String child, String app) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Autres contenus préoccupants pour $child sur $app ($count)',
      one: 'Un autre contenu préoccupant pour $child sur $app',
    );
    return '$_temp0';
  }

  @override
  String socialAlertLatestContentAt(String time) {
    return 'Dernier à $time';
  }

  @override
  String get socialContextFlaggedContentLabel => 'Contenu signalé';

  @override
  String get alertCategoryHelplineVisit => 'Services d’aide et d’urgence';

  @override
  String get alertTitleHelplineVisit =>
      'Connexion à un service d’aide ou d’urgence';

  @override
  String alertBodyHelplineVisit(String service) {
    return 'Cet appareil a essayé de se connecter à $service. Cela peut se produire en arrière-plan, même si personne n’a ouvert la page. Ce service reste toujours accessible.';
  }

  @override
  String get alertBodyHelplineVisitNoName =>
      'Cet appareil a essayé de se connecter à un service d’aide ou d’urgence. Cela peut se produire en arrière-plan, même si personne n’a ouvert la page. Ce service reste toujours accessible.';

  @override
  String get usageArchiveTailLabel => 'Avant la mise à jour du fuseau horaire';

  @override
  String get setupMonitoringInAppSearchOnNote =>
      'Activé pour ce profil. Vous pouvez le modifier à tout moment dans « Suivi social ».';

  @override
  String get setupMonitoringInAppSearchOffNote =>
      'Désactivé pour ce profil. Vous pouvez le modifier à tout moment dans « Suivi social ».';

  @override
  String get setupMonitoringInAppSearchLoading =>
      'Vérification du réglage actuel…';

  @override
  String get setupMonitoringInAppSearchLoadFailed =>
      'Impossible de charger le réglage de recherche actuel.';

  @override
  String get planTitle => 'Forfait famille';

  @override
  String get planIntro =>
      'Un seul forfait couvre tous les enfants et appareils de votre famille.';

  @override
  String get planActive => 'Votre forfait famille est actif.';

  @override
  String planRenewsOn(String date) {
    return 'Renouvellement le $date';
  }

  @override
  String planEndsOn(String date) {
    return 'Se termine le $date';
  }

  @override
  String get planAppStoreName => 'l’App Store';

  @override
  String planGrace(String store) {
    return 'Votre dernier paiement n’a pas abouti. Mettez rapidement à jour votre moyen de paiement dans $store, sinon OSRA sera suspendu et ne protégera plus les appareils de vos enfants.';
  }

  @override
  String get planGraceCoParent =>
      'Le dernier paiement de votre forfait famille n’a pas abouti. Demandez au propriétaire de la famille de mettre rapidement à jour le moyen de paiement, sinon OSRA sera suspendu et ne protégera plus les appareils de vos enfants.';

  @override
  String planOnHold(String store) {
    return 'OSRA est suspendu, car votre paiement n’a pas abouti. Les appareils de vos enfants ne sont pas protégés. Mettez à jour votre moyen de paiement dans $store pour reprendre. Les appareils restent associés.';
  }

  @override
  String get planOnHoldCoParent =>
      'OSRA est suspendu, car un paiement n’a pas abouti. Les appareils de vos enfants ne sont pas protégés. Demandez au propriétaire de la famille de mettre à jour le moyen de paiement. Les appareils restent associés.';

  @override
  String planPaused(String store) {
    return 'OSRA est suspendu, car l’abonnement est en pause. Les appareils de vos enfants ne sont pas protégés. Réactivez l’abonnement dans $store pour reprendre.';
  }

  @override
  String get planPausedCoParent =>
      'OSRA est suspendu, car l’abonnement est en pause. Les appareils de vos enfants ne sont pas protégés. Demandez au propriétaire de la famille de le réactiver.';

  @override
  String planPending(String store) {
    return 'Votre paiement est toujours en cours de traitement par $store. Le forfait commencera dès qu’il sera validé.';
  }

  @override
  String planEnding(String date) {
    return 'Votre forfait famille se termine le $date. Ensuite, OSRA ne protégera plus les appareils de vos enfants.';
  }

  @override
  String get planEnded =>
      'Votre forfait famille est terminé. Les appareils de vos enfants ne sont pas protégés.';

  @override
  String get planNone => 'Votre famille n’a pas encore de forfait.';

  @override
  String get planUnknown =>
      'Cette version de l’application ne peut pas afficher votre forfait. Mettez à jour l’application OSRA.';

  @override
  String get planMonthly => 'Mensuel';

  @override
  String get planYearly => 'Annuel';

  @override
  String planPricePerMonth(String price) {
    return '$price par mois';
  }

  @override
  String planPricePerYear(String price) {
    return '$price par an';
  }

  @override
  String get planSubscribe => 'S’abonner';

  @override
  String get planResubscribe => 'Se réabonner';

  @override
  String planAutoRenewNote(String store) {
    return 'L’abonnement se renouvelle automatiquement jusqu’à son annulation. Vous pouvez l’annuler à tout moment dans $store.';
  }

  @override
  String get planTermsLink => 'Conditions d’utilisation';

  @override
  String get planPrivacyLink => 'Politique de confidentialité';

  @override
  String get planRestore => 'Restaurer les achats';

  @override
  String get planRestoreNone =>
      'Aucun achat trouvé pour ce compte sur la boutique.';

  @override
  String planManage(String store) {
    return 'Gérer dans $store';
  }

  @override
  String get planUpdatePayment => 'Mettre à jour le paiement';

  @override
  String planOtherStore(String store) {
    return 'Ce forfait a été acheté sur $store et y est géré.';
  }

  @override
  String get planOwnerOnly =>
      'Seul le propriétaire de la famille peut s’abonner ou modifier le forfait.';

  @override
  String get planConfirmEmail =>
      'Confirmez d’abord votre adresse e-mail, puis abonnez-vous. Aucun montant n’a été débité.';

  @override
  String planStoreUnavailable(String store) {
    return 'Impossible de joindre $store pour le moment. Réessayez plus tard.';
  }

  @override
  String planPurchaseFailed(String store) {
    return 'L’opération a échoué. Si un paiement apparaît dans $store, appuyez sur « Restaurer les achats ».';
  }

  @override
  String get planConfirming =>
      'Votre paiement a été accepté et sa confirmation est toujours en cours. Ne payez pas une deuxième fois.';

  @override
  String get planCheckAgain => 'Vérifier à nouveau';

  @override
  String get planOtherFamily => 'Cet achat est lié à un autre compte famille.';

  @override
  String get planLoadFailed => 'Impossible de charger votre forfait.';

  @override
  String get commandResetPin => 'Réinitialiser le code parental';

  @override
  String get statusUnconfirmed => 'Non confirmé par l’appareil';

  @override
  String resetPinTitle(String device) {
    return 'Réinitialiser le code parental sur $device';
  }

  @override
  String get resetPinIntro =>
      'Choisissez un nouveau code parental pour le téléphone de votre enfant. Votre enfant saura que le code a été réinitialisé, mais ne le verra pas.';

  @override
  String get resetPinNew => 'Nouveau code';

  @override
  String get showPin => 'Afficher le code';

  @override
  String get hidePin => 'Masquer le code';

  @override
  String get resetPinRepeat => 'Répétez le code';

  @override
  String get resetPinRule => 'Utilisez de 4 à 8 chiffres.';

  @override
  String get resetPinWeak =>
      'Ce code est trop facile à deviner. Choisissez-en un autre.';

  @override
  String get resetPinMismatch => 'Les deux codes ne correspondent pas.';

  @override
  String resetPinOpenIphone(String button) {
    return 'Ouvrez OSRA Kids sur l’iPhone de votre enfant, puis appuyez ici sur « $button ».';
  }

  @override
  String get resetPinProof => 'Confirmez votre identité';

  @override
  String get resetPinWrongProof =>
      'Ce mot de passe ou ce code d’authentification est incorrect. Le code parental n’a pas changé.';

  @override
  String get resetPinWaiting =>
      'Envoyé. En attente du téléphone de votre enfant';

  @override
  String get resetPinWaitingDetail =>
      'Le téléphone doit être allumé et connecté à Internet. La demande expire après 15 minutes.';

  @override
  String get resetPinChanged => 'Code parental modifié';

  @override
  String resetPinStillOpen(String name) {
    return 'Le téléphone de $name a été ouvert avec l’ancien code et l’est peut-être encore. Vous pouvez le verrouiller maintenant.';
  }

  @override
  String get resetPinLockNow => 'Verrouiller maintenant';

  @override
  String get resetPinNotDelivered => 'Non transmis';

  @override
  String get resetPinNotDeliveredDetail =>
      'Le téléphone de votre enfant n’a pas reçu le nouveau code à temps. L’ancien code fonctionne toujours.';

  @override
  String get resetPinUnconfirmed =>
      'Impossible de confirmer si le code parental a changé';

  @override
  String get resetPinUnconfirmedDetail =>
      'Le téléphone de votre enfant a reçu la demande mais n’a pas répondu. Essayez d’abord le nouveau code sur ce téléphone. S’il ne fonctionne pas, utilisez l’ancien.';

  @override
  String get resetPinReplaced => 'Remplacé par une demande plus récente';

  @override
  String get resetPinUnknown => 'Impossible de vérifier le résultat';

  @override
  String get resetPinCheckAgain => 'Vérifier à nouveau';

  @override
  String get resetPinNotSupported =>
      'Pas encore pris en charge sur cet appareil';

  @override
  String get resetPinCannotCheck =>
      'Impossible de vérifier le téléphone de votre enfant. Ouvrez OSRA Kids sur ce téléphone et réessayez.';

  @override
  String get resetPinNotPaired =>
      'Le téléphone de votre enfant n’est plus connecté. Associez-le d’abord à nouveau.';

  @override
  String waitAfterReset(String time) {
    return 'La vérification en deux étapes de votre compte a été réinitialisée. Pour protéger votre famille, vous pourrez le faire après $time.';
  }

  @override
  String familyDeletionTitle(String time) {
    return 'Votre famille sera supprimée le $time';
  }

  @override
  String get familyDeletionMine =>
      'Quelqu’un disposant de votre mot de passe a demandé cette suppression sur le web. Si vous ne le souhaitez pas, annulez-la ici.';

  @override
  String get familyDeletionByOwner =>
      'Le propriétaire a demandé cette suppression sur le web. Si cela vous surprend, parlez-en au propriétaire ou annulez-la ici.';

  @override
  String familyDeletionOwnerOnly(String email) {
    return 'Le propriétaire a de nouveau demandé cette suppression sur le web. Cette fois, seul le propriétaire peut annuler. Si vous pensez que le propriétaire ne l’a pas demandée, écrivez à $email.';
  }

  @override
  String get familyDeletionCancel => 'Annuler la suppression';

  @override
  String get familyDeletionCancelled => 'La suppression est annulée';

  @override
  String get familyDeletionCancelledMine =>
      'Rien n’a été supprimé. Si vous n’êtes pas à l’origine de cette demande, quelqu’un connaît votre mot de passe. Choisissez-en un nouveau dès maintenant.';

  @override
  String get familyDeletionNothingDeleted => 'Rien n’a été supprimé.';

  @override
  String get familyDeletionTooLate => 'Cela ne peut plus être annulé';

  @override
  String get familyDeletionTooLateBody =>
      'La suppression a commencé ou est déjà terminée.';

  @override
  String get familyDeletionEnded => 'Suppression arrêtée';

  @override
  String get familyDeletionEndedBody =>
      'Rien n’a été supprimé. Si vous voulez toujours supprimer la famille, demandez un nouveau lien.';

  @override
  String get familyDeletionEndedChanged =>
      'Votre mot de passe ou un moyen de connexion a changé, nous avons donc arrêté la suppression. Rien n’a été supprimé. Si vous voulez toujours supprimer la famille, demandez un nouveau lien.';

  @override
  String get familyDeletionEndedUsed =>
      'Quelqu’un a utilisé votre compte dans l’application OSRA, nous avons donc arrêté la suppression. Rien n’a été supprimé. Si vous souhaitez toujours supprimer la famille, demandez un nouveau lien.';

  @override
  String get familyDeletionEndedFamily =>
      'Quelque chose a changé dans la famille, nous avons donc arrêté la suppression. Rien n’a été supprimé. Si vous voulez toujours supprimer la famille, demandez un nouveau lien.';

  @override
  String resetPinRecentChange(String time) {
    return 'Votre mot de passe ou vos codes de connexion ont changé récemment. Pour protéger votre famille, vous pourrez réinitialiser un code parental après $time.';
  }

  @override
  String resetPinLimit(String time) {
    return 'Trop de réinitialisations du code sur cet appareil. Réessayez après $time.';
  }

  @override
  String get commandRefusedPinNotChanged =>
      'Le code parental n’a pas été modifié sur le téléphone de votre enfant. Le code actuel fonctionne toujours.';

  @override
  String get commandRefusedPinExpired =>
      'Le code parental n’a pas été modifié. Vérifiez la date et l’heure sur le téléphone de votre enfant, puis réessayez.';

  @override
  String get alertTitleDevicePinReset =>
      'Réinitialisation du code parental envoyée';

  @override
  String get alertTitleDevicePinResetRefused =>
      'Réinitialisation du code parental refusée';

  @override
  String alertBodyDevicePinReset(String who, String device) {
    return '$who a envoyé un nouveau code parental à $device. L’ancien code cessera de fonctionner dès que le téléphone l’aura reçu.';
  }

  @override
  String alertBodyDevicePinResetRefused(String who, String device) {
    return '$who a essayé de réinitialiser le code parental sur $device. OSRA a refusé, car le mot de passe ou les codes de connexion de ce compte ont changé au cours des dernières 24 heures.';
  }

  @override
  String get childNotAvailableYet =>
      'OSRA n’est pas encore disponible pour cet enfant.';

  @override
  String get childNoLongerAvailable =>
      'OSRA n’est plus disponible pour cet enfant.';

  @override
  String rulesDaysValue(String days, String value) {
    return '$days : $value';
  }

  @override
  String rulesTimeRange(String start, String end) {
    return '$start – $end';
  }

  @override
  String rulesNameAndTime(String name, String time) {
    return '$name, $time';
  }

  @override
  String get rulesNoSchoolDays => 'Aucun jour d’école choisi';

  @override
  String rulesCategoriesBlocked(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count catégories bloquées',
      one: '1 catégorie bloquée',
      zero: 'Aucune catégorie bloquée',
    );
    return '$_temp0';
  }

  @override
  String get rulesSafeSearchOn => 'SafeSearch activé';

  @override
  String get rulesSafeSearchOff => 'SafeSearch désactivé';

  @override
  String rulesAppsBlocked(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count apps bloquées',
      one: '1 app bloquée',
    );
    return '$_temp0';
  }

  @override
  String rulesAppsLimited(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count apps avec limite de temps',
      one: '1 app avec limite de temps',
    );
    return '$_temp0';
  }

  @override
  String rulesAppsAlwaysAllowed(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count apps toujours autorisées',
      one: '1 app toujours autorisée',
    );
    return '$_temp0';
  }

  @override
  String get rulesAppsNone => 'Aucune app bloquée ni limitée';

  @override
  String get rulesRoutinesNone => 'Aucune routine pour l’instant';

  @override
  String rulesRoutinesMore(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count autres',
      one: '1 autre',
    );
    return '$_temp0';
  }

  @override
  String get alertsNeedsYou => 'À traiter';

  @override
  String get alertsNothingNeedsYou => 'Rien à traiter pour le moment';

  @override
  String alertsCountAtLeast(String count) {
    return '$count+';
  }

  @override
  String alertsDayAndTime(String day, String time) {
    return '$day, $time';
  }

  @override
  String get alertReviewPending => 'Marquage comme examinée…';

  @override
  String get alertReviewNewMessage =>
      'Un autre message a été signalé. Examinez-le pour retirer cette alerte.';

  @override
  String get alertReviewSeeMessage => 'Voir le message';

  @override
  String get alertReviewUpdated =>
      'Cette alerte a été mise à jour. Vérifiez-la à nouveau avant de la marquer comme examinée.';

  @override
  String get alertReviewNotAllowed =>
      'Votre réponse a été enregistrée. Demandez au propriétaire de la famille de vous autoriser à marquer les alertes comme examinées.';

  @override
  String get alertReviewOffline =>
      'Impossible de marquer l’alerte comme examinée. Vérifiez votre connexion et réessayez.';

  @override
  String get alertReviewRateLimited =>
      'Trop de demandes pour le moment. Attendez un instant et réessayez.';

  @override
  String get alertReviewFailed =>
      'Impossible de marquer l’alerte comme examinée. Réessayez.';

  @override
  String get alertReviewFailedAnswerSaved =>
      'Votre réponse a été enregistrée. Impossible de marquer cette alerte comme examinée. Réessayez.';

  @override
  String get noConnectionStaysSignedIn =>
      'Votre session reste ouverte sur ce téléphone. OSRA essaie toujours de se connecter.';

  @override
  String get signOutFailed =>
      'Impossible de vous déconnecter. Vérifiez votre connexion et réessayez.';

  @override
  String get insightsTimeByAppTitle => 'Temps par appli et catégorie';

  @override
  String insightsLatest(String item) {
    return 'Dernière activité : $item';
  }

  @override
  String insightsItemWithKind(String item, String kind) {
    return '$item ($kind)';
  }

  @override
  String insightsMostUsed(String app, String time) {
    return 'La plus utilisée : $app, $time';
  }

  @override
  String insightsCallsAndTextsCount(String calls, String texts) {
    return '$calls, $texts';
  }

  @override
  String get insightsHistoryRowNote => 'Jour par jour, avec les sites visités';

  @override
  String removeNamedItem(String name) {
    return 'Supprimer $name';
  }

  @override
  String insightsLastDays(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count derniers jours',
      one: 'Dernier jour',
    );
    return '$_temp0';
  }

  @override
  String get quotedMaskDate => '[date]';

  @override
  String get quotedMaskNumber => '[numéro]';

  @override
  String get quotedMaskPhone => '[numéro de téléphone]';

  @override
  String get quotedMaskEmail => '[adresse e-mail]';

  @override
  String pinOpenUntil(String time) {
    return 'Ouvert jusqu’à $time';
  }

  @override
  String get pinOpenUntilParentLocks =>
      'Ouvert jusqu’à ce qu’un parent le reverrouille';

  @override
  String get pinOpenedWithPin => 'Ouvert avec le code PIN parental';

  @override
  String pinLockedAgainAt(String time) {
    return 'Verrouillé de nouveau à $time';
  }

  @override
  String pinLockNotConfirmed(String time) {
    return 'Devrait être verrouillé de nouveau depuis $time. Pas encore confirmé.';
  }

  @override
  String get alertTitleComputerZone =>
      'Le fuseau horaire de cet ordinateur a été modifié';

  @override
  String alertBodyComputerZone(String newZone, String oldZone) {
    return 'L’ordinateur indique maintenant $newZone. L’heure du coucher et les limites de temps suivent toujours $oldZone. Si vous avez déménagé ou si vous êtes en voyage, utilisez le nouveau fuseau horaire. Sinon, gardez l’ancien.';
  }

  @override
  String alertTitleUpdateNotConfirmed(String computer) {
    return 'Mise à jour non confirmée sur $computer';
  }

  @override
  String get alertTitleUpdateNotConfirmedGeneric => 'Mise à jour non confirmée';

  @override
  String alertBodyUpdateNotConfirmed(String computer) {
    return 'OSRA Kids est en cours de mise à jour sur $computer et n’a pas encore répondu. D’ici là, le verrouillage, le filtre web et SOS peuvent ne pas y fonctionner. Si ce message reste affiché, redémarrez l’ordinateur.';
  }

  @override
  String computerZoneUse(String zone) {
    return 'Utiliser $zone';
  }

  @override
  String computerZoneKeep(String zone) {
    return 'Garder $zone';
  }

  @override
  String computerZoneKept(String newZone, String oldZone) {
    return 'L’horloge de cet ordinateur indique $newZone. L’heure du coucher et les limites de temps suivent $oldZone.';
  }

  @override
  String get alertTitlePinPaused =>
      'Le code parental est en pause sur cet ordinateur';

  @override
  String get alertBodyPinPaused =>
      'OSRA Kids n’a pas pu lire le nombre de tentatives de code PIN. Par sécurité, le code parental fonctionnera de nouveau dans 1 heure. Vous pouvez déverrouiller l’ordinateur depuis votre téléphone à tout moment.';

  @override
  String get authenticatorNeeded =>
      'Pour cette étape, il vous faut une application d’authentification. Configurez-la une seule fois, puis revenez ici.';

  @override
  String get resetPinAfterAuthenticator =>
      'Vous pourrez réinitialiser un code parental 24 heures après la configuration de l’application d’authentification.';

  @override
  String get alertTitleAfterRestore =>
      'Veuillez vérifier les paramètres de votre famille';

  @override
  String alertBodyAfterRestoreCheckSettings(String from, String to) {
    return 'Nous avons dû restaurer OSRA à partir d’une sauvegarde. Les modifications effectuées entre $from et $to peuvent manquer. Veuillez vérifier ces éléments une fois :';
  }

  @override
  String get alertAfterRestoreRules =>
      'Règles, limites de temps et sites bloqués : tout est-il réglé comme vous l’aviez défini ?';

  @override
  String get alertAfterRestoreNotifications =>
      'Notifications et vérifications des messages : les bonnes personnes et les bonnes alertes sont-elles activées ?';

  @override
  String get alertAfterRestoreBirthDates =>
      'Dates de naissance : sont-elles toujours exactes pour chaque enfant ?';

  @override
  String get alertAfterRestoreDevices =>
      'Appareils : si vous avez connecté un appareil pendant cette période, connectez-le à nouveau. Ouvrez la page de votre enfant et appuyez sur « Associer un appareil ».';

  @override
  String alertAfterRestoreTime(String time, String zone) {
    return '$time ($zone)';
  }

  @override
  String get alertAfterRestoreButton => 'Vérifier les paramètres';

  @override
  String deleteAccountStillBilled(String store) {
    return 'La suppression de votre compte n’annule pas votre abonnement. Annulez-le d’abord dans $store, sinon les prélèvements continueront.';
  }

  @override
  String trialSignupTitle(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: '$days jours gratuits',
      one: '1 jour gratuit',
    );
    return '$_temp0';
  }

  @override
  String get trialSignupStart =>
      'Vos jours gratuits commencent quand vous confirmez votre adresse e-mail. Aucun moyen de paiement n’est nécessaire et rien n’est débité automatiquement. Vous pouvez vous abonner à tout moment.';

  @override
  String trialSignupPrice(String month, String year) {
    return 'Après les jours gratuits, l’abonnement coûte $month par mois ou $year par an.';
  }

  @override
  String trialSignupPriceLater(String store) {
    return 'Le prix s’affiche dans $store avant que vous vous abonniez.';
  }

  @override
  String get trialSignupEnd =>
      'Sans abonnement, OSRA est suspendu après les jours gratuits et ne protège plus les appareils de vos enfants.';

  @override
  String get trialActive => 'Votre essai gratuit est en cours.';

  @override
  String trialDaysLeft(int days, String date) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: 'Il reste $days jours. L’essai gratuit se termine le $date.',
      one: 'Il reste 1 jour. L’essai gratuit se termine le $date.',
    );
    return '$_temp0';
  }

  @override
  String get trialNoCharge =>
      'Rien n’est débité automatiquement. Sans abonnement, OSRA est suspendu après l’essai gratuit et ne protège plus les appareils de vos enfants.';

  @override
  String trialLostDays(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other:
          'Si vous vous abonnez maintenant, vous payez aujourd’hui et perdez les $days jours gratuits restants.',
      one:
          'Si vous vous abonnez maintenant, vous payez aujourd’hui et perdez votre dernier jour gratuit.',
    );
    return '$_temp0';
  }

  @override
  String trialEnding(String date) {
    return 'Votre essai gratuit se termine le $date. Sans abonnement, OSRA ne protégera plus ensuite les appareils de vos enfants.';
  }

  @override
  String get trialEnded =>
      'Votre essai gratuit est terminé. OSRA a besoin d’un abonnement pour protéger les appareils de vos enfants.';

  @override
  String get pairNeedsPlan =>
      'Pour connecter votre premier appareil, votre famille a besoin d’un abonnement.';

  @override
  String planFinalPrice(String store) {
    return 'Avant le paiement, $store affiche le prix final, taxes éventuelles comprises.';
  }
}
