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
      'Cela supprime toute votre famille: chaque enfant, chaque appareil et tous les autres parents. Il ne peut pas être défait.';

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
      'Chaque appareil apparié n’est pas lié et l’agent cesse de surveiller.';

  @override
  String get deleteAccountFamilyStopsParents =>
      'Le compte de tous les parents, y compris le vôtre.';

  @override
  String get deleteAccountSelfStopsTitle => 'Ce qui est supprimé';

  @override
  String get deleteAccountSelfStopsAccount =>
      'Votre compte et votre connexion. La famille continue de travailler sans vous.';

  @override
  String get deleteAccountSelfStopsFamilyKept =>
      'Les enfants restent surveillés par le reste de la famille.';

  @override
  String deleteAccountTypeEmail(String email) {
    return 'Saisissez votre adresse e-mail pour confirmer : $email';
  }

  @override
  String get deleteAccountTypeHint => 'La suppression n’a pas d’annulation.';

  @override
  String get deleteAccountSubmit => 'Supprimer le compte';

  @override
  String get deleteAccountBusy => 'Supprimer...';

  @override
  String get deleteAccountPasswordRequired =>
      'Entrez votre mot de passe. Un code seul ne peut pas supprimer un compte.';

  @override
  String get deleteAccountReauthFailed =>
      'Ce mot de passe ou code n’a pas été accepté. Rien n’a été supprimé.';

  @override
  String get deleteAccountMfaReenroll =>
      'Votre compte nécessite une vérification en deux étapes, mais aucun authentificateur n’est configuré.';

  @override
  String get deleteAccountConsentHeld =>
      'Vous détenez des enregistrements de consentement pour un enfant dans une autre famille, de sorte que ce compte ne peut pas encore être supprimé.';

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
  String get tryAgain => 'Réessayez';

  @override
  String get retry => 'Réessayer';

  @override
  String get dismiss => 'Rejeter';

  @override
  String get system => 'Système';

  @override
  String get light => 'Lumière';

  @override
  String get dark => 'Dark';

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
  String get saving => 'Enregistrer...';

  @override
  String minutesShort(int minutes) {
    return '$minutes min';
  }

  @override
  String get appTagline => 'OSRA ⁇  contrôle parental pour votre famille';

  @override
  String get serverLabel => 'Serveur';

  @override
  String get serverHint => 'http://host:port';

  @override
  String serverShown(String url) {
    return 'Serveur: $url';
  }

  @override
  String get invalidServer =>
      'Saisissez une adresse de serveur valide, par exemple http://serveur.exemple:3000.';

  @override
  String get emailLabel => 'Adresse électronique';

  @override
  String get passwordLabel => 'Mot de passe';

  @override
  String get mfaCodeLabel => 'Code d’authentification';

  @override
  String get mfaCodeHelper =>
      'Seulement si la vérification en deux étapes est activée pour votre compte.';

  @override
  String get signIn => 'Se connecter';

  @override
  String get createAccount => 'Créer un compte';

  @override
  String get consentRequired =>
      'Pour créer un compte, veuillez cocher cette case.';

  @override
  String get familyNameLabel => 'Nom';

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
  String get regionOther => 'Autres';

  @override
  String get register => 'Registre';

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
  String get authEmailInvalid => 'Entrez une adresse email valide.';

  @override
  String get authFieldsInvalid =>
      'Certains détails n’ont pas été acceptés. Vérifiez le formulaire et réessayez.';

  @override
  String get familyMapTooltip => 'Carte familiale';

  @override
  String get alertsTooltip => 'Alertes';

  @override
  String get familyMembersMenu => 'Membres de famille';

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
  String get settingsValueOn => 'En';

  @override
  String get settingsValueOff => 'Off';

  @override
  String get settingsSignOutAllTitle =>
      'Se déconnecter de tous les appareils ?';

  @override
  String get settingsSignOutAllBody =>
      'Vous devrez vous connecter à nouveau sur chaque appareil qui utilise votre compte, y compris celui-ci.';

  @override
  String get settingsSignOutAllConfirm => 'Signer partout';

  @override
  String get settingsSecurityCardTitle =>
      'Terminer la sécurisation de votre compte';

  @override
  String get settingsSecurityCardLine =>
      'La vérification en deux étapes est désactivée';

  @override
  String get settingsSecurityCardButton => 'Allumez';

  @override
  String get settingsTimeZone => 'Fuseau horaire';

  @override
  String get signOutTooltip => 'Se déconnecter';

  @override
  String get familyLoadFailed =>
      'Impossible de charger votre famille. Vérifiez votre connexion et réessayez.';

  @override
  String get noChildrenYet =>
      'Pas encore d’enfants ⁇  appuyez sur \"Ajouter un enfant\"';

  @override
  String get addChild => 'Ajouter un enfant';

  @override
  String get statusOnline => 'en ligne';

  @override
  String get statusOffline => 'hors ligne';

  @override
  String get noLocationYet => 'Pas encore d’emplacement';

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
    return '$app  ⁇  ${minutes}m aujourd’hui';
  }

  @override
  String wellbeingScore(int score) {
    return 'Bien-être $score/100';
  }

  @override
  String get wellbeingUsage => 'utilisation';

  @override
  String get wellbeingSocial => 'sociaux';

  @override
  String get wellbeingSafety => 'sécurité';

  @override
  String get paused => 'En pause';

  @override
  String get internet => 'Internet';

  @override
  String pauseInternetTitle(String name) {
    return 'Suspendre l’accès à Internet pour $name ?';
  }

  @override
  String resumeInternetTitle(String name) {
    return 'Rétablir l’accès à Internet pour $name ?';
  }

  @override
  String get pauseInternetBody => 'Les apps éducatives restent accessibles.';

  @override
  String get resumeInternetBody =>
      'Toutes les apps et tous les sites sont à nouveau accessibles.';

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
  String get consentMethodSmsPlus => 'SMS suivi d’une confirmation';

  @override
  String get consentMethodKba => 'Questions de vérification d’identité';

  @override
  String get consentMethodFaceMatch => 'Comparaison des visages';

  @override
  String get consentMethodCreditCard => 'Carte bancaire';

  @override
  String get jurisdictionLabel => 'Où vit votre famille ?';

  @override
  String get childNameLabel => 'Nom de l’enfant';

  @override
  String get birthYearLabel => 'Année de naissance';

  @override
  String get childFallback => 'Enfant';

  @override
  String get tabOverview => 'Aperçu général';

  @override
  String get tabApps => 'Apps';

  @override
  String get tabSocial => 'Social';

  @override
  String get tabLocation => 'Emplacement';

  @override
  String get tabAlerts => 'Alertes';

  @override
  String get reportsTooltip => 'Rapports';

  @override
  String get searchSafetyTooltip => 'Recherche & sécurité web';

  @override
  String get editRules => 'Modifier les règles';

  @override
  String bornYear(int year) {
    return 'Né $year';
  }

  @override
  String get socialMonitoringTitle => 'Suivi social';

  @override
  String get devices => 'Appareils';

  @override
  String get pairADevice => 'Jumeler un appareil';

  @override
  String get noDevicesRegistered => 'Aucun appareil enregistré';

  @override
  String get removeDevice => 'Retirer l’appareil';

  @override
  String removeDeviceConfirmTitle(String device) {
    return 'Supprimer $device?';
  }

  @override
  String get removeDeviceConfirmBody =>
      'Ce téléphone ne sera plus protégé. Pour l’utiliser à nouveau, vous devez le coupler à nouveau.';

  @override
  String removeDeviceSuccess(String device) {
    return '$device a été supprimé.';
  }

  @override
  String get removeDeviceFailed =>
      'Impossible de supprimer l’appareil. Vérifiez votre connexion et réessayez.';

  @override
  String lastSeenLabel(String time) {
    return 'Dernière vue: $time';
  }

  @override
  String get deliveryStatus => 'Statut de livraison';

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
      'Vérification de la livraison des commandes...';

  @override
  String get commandDeliveryUnavailable => 'Commande non disponible';

  @override
  String get noCommandsYet => 'Pas encore de commandes';

  @override
  String latestCommand(String type, String status, String time) {
    return 'Dernières: $type  ⁇  $status  ⁇  $time';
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
  String get windDown => 'Wind down';

  @override
  String get windDownBody =>
      'L’appareil affiche un avertissement doux au coucher, puis se verrouille.';

  @override
  String get windDownSubtitle =>
      'Avertissement doux, puis l’écran se verrouille';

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
      'Impossible de démarrer la mise hors tension. Vérifiez votre connexion et réessayez.';

  @override
  String commandQueued(String command, String device) {
    return '$command en file d’attente pour $device ⁇  l’appareil ne l’a pas encore confirmé.';
  }

  @override
  String netQueued(String action, String device) {
    return '$action en file d’attente pour $device ⁇  l’appareil ne l’a pas encore confirmé.';
  }

  @override
  String get commandFailed =>
      'Impossible d’envoyer la commande. Vérifiez votre connexion et réessayez.';

  @override
  String commandErrorForbidden(String command, String device) {
    return 'Vous n’avez pas la permission d’envoyer $command à $device. Votre propriétaire familial peut vous donner accès.';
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
    return '$command n’a pas été envoyé à $device : le consentement de cet enfant a été donné pour une région différente de celle de votre famille, la surveillance est donc suspendue.';
  }

  @override
  String commandRefusedBackgroundLocation(String command, String device) {
    return '$command n’a pas été envoyé à $device : le téléphone n’a pas donné l’emplacement « Autoriser tout le temps », donc les alertes Localiser et géofence ne peuvent pas l’atteindre. Demandez à votre enfant d’ouvrir OSRA et de l’accorder.';
  }

  @override
  String commandRefusedLocationPermission(String command, String device) {
    return '$command n’a pas été envoyé à $device : le téléphone n’a pas d’autorisation d’emplacement. Demandez à votre enfant d’ouvrir OSRA et accordez l’emplacement.';
  }

  @override
  String get commandRefusedLockScreen =>
      'Le verrouillage ne peut pas rester actif sur le téléphone de votre enfant. Activez le service d’accessibilité d’OSRA sur cet appareil.';

  @override
  String get commandRefusedWebFilter =>
      'Le filtre Web n’est pas configuré sur le téléphone de votre enfant, donc Internet n’a pas été mis en pause.';

  @override
  String get commandRefusedWebFilterStart =>
      'La pause Internet ne pouvait pas démarrer sur le téléphone de votre enfant. Ouvrez OSRA là et essayez à nouveau.';

  @override
  String get commandRefusedUnsupportedCommand =>
      'Mettez à jour OSRA sur le téléphone de votre enfant pour utiliser cette commande.';

  @override
  String commandRefusedNotSupported(String command, String device) {
    return '$command n’est pas disponible sur $device : cette version de téléphone ou d’application ne peut pas le faire, donc rien n’a été envoyé.';
  }

  @override
  String get commandRefusedInvalidPayload =>
      'Le téléphone a rejeté les paramètres de cette commande.';

  @override
  String get rulesBehindHint =>
      'Le téléphone n’a pas encore pris ce changement.';

  @override
  String get rulesWaitingFirstApply =>
      'Attendre que le téléphone applique des règles.';

  @override
  String get rulesLoadFailed =>
      'Impossible de charger les règles. Vérifiez votre connexion et réessayez.';

  @override
  String get noPerAppRules => 'Pas de règles par application';

  @override
  String get appActionBlock => 'Bloquer';

  @override
  String get appActionTimeLimit => 'Délai';

  @override
  String get appActionAllow => 'Autoriser';

  @override
  String get locationLoadFailed =>
      'Impossible de charger l’emplacement. Vérifiez votre connexion et réessayez.';

  @override
  String get noLocationReported => 'Aucun emplacement n’a encore été signalé';

  @override
  String accuracyLabel(int meters, String time) {
    return 'Précision  ⁇ $meters m  ⁇  $time';
  }

  @override
  String accuracyShort(int meters) {
    return '±$meters m';
  }

  @override
  String get mapPreview => 'Aperçu de la carte';

  @override
  String get locationHistoryLoadFailed =>
      'Impossible de charger l’historique de localisation. Vérifiez votre connexion et réessayez.';

  @override
  String get noLocationHistoryToday =>
      'Pas d’historique de localisation pour aujourd’hui';

  @override
  String get todaysRoute => 'La route d’aujourd’hui';

  @override
  String get back15Tooltip => 'Retour 15 min';

  @override
  String get forward15Tooltip => 'En avant 15 min';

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
      'Ce changement n’a pas été sauvegardé : le consentement de cet enfant a été donné pour une région différente de celle de votre famille. Ouvrir Consentement parental sur la page de l’enfant pour plus de détails.';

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
  String get p04AgeLabel => 'Âge';

  @override
  String p04AgeRange(String min, String max) {
    return 'Entrez un âge de $min à $max.';
  }

  @override
  String get p04AddTitle => 'Ajouter un enfant';

  @override
  String get familyDone => 'Fait';

  @override
  String get familyMembersTitle => 'Membres de famille';

  @override
  String get familyParentsHeading => 'Parents';

  @override
  String get familyNoParents => 'Aucun parent trouvé';

  @override
  String get familyInviteMember => 'Inviter un membre';

  @override
  String get familyPendingInvites => 'En attente d’invitations';

  @override
  String get familyInvitesLoadFailed =>
      'Impossible de charger les invitations. Vérifiez votre connexion et réessayez.';

  @override
  String get familyNoPendingInvites => 'Aucune invitation en attente';

  @override
  String get familyRevokeInvite => 'Révoquer l’invitation';

  @override
  String familyInviteRevoked(String email) {
    return 'Inviter à $email révoqué';
  }

  @override
  String get familyRevokeFailed =>
      'Impossible de révoquer l’invitation. Vérifiez votre connexion et réessayez.';

  @override
  String get familyEnterEmail => 'Entrez une adresse email';

  @override
  String get familyInviteSent => 'Inviter envoyé';

  @override
  String get familyEmailLabel => 'Adresse électronique';

  @override
  String get familyRoleLabel => 'Rôle';

  @override
  String get familyRoleCoParent => 'Coparent';

  @override
  String get familyRoleGuardian => 'Guardian';

  @override
  String get familyPermissions => 'Autorisations';

  @override
  String get listSeparator => ', ';

  @override
  String familyInviteSentTo(String email) {
    return 'Inviter envoyé à $email.';
  }

  @override
  String get familyTokenExplanation =>
      '(test build: partagez ce jeton ⁇  les registres parents invités, puis les POST acceptent avec lui)';

  @override
  String get familySendInvite => 'Envoyer une invitation';

  @override
  String get familyCopyToken => 'Copier le jeton';

  @override
  String get familyTokenCopied => 'Jeton copié';

  @override
  String get familyPermRules => 'Règles';

  @override
  String get familyPermLocation => 'Emplacement';

  @override
  String get familyPermAlerts => 'Alertes';

  @override
  String get familyPermSocial => 'Social';

  @override
  String get familyMapTitle => 'Carte familiale';

  @override
  String get familyMapAddGeofence => 'Ajouter une barrière';

  @override
  String familyMapLastUpdate(String time) {
    return 'Dernière mise à jour : $time';
  }

  @override
  String get familyMapLastUpdateUnknown => 'inconnu';

  @override
  String familyMapBattery(int pct) {
    return 'Batterie: $pct%';
  }

  @override
  String get familyMapRing => 'Appareil à anneau';

  @override
  String get familyMapLock => 'Dispositif de verrouillage';

  @override
  String familyMapRingQueued(String model) {
    return 'Ring mis en file d’attente pour $model ⁇  l’appareil ne l’a pas encore confirmé.';
  }

  @override
  String familyMapLockQueued(String model) {
    return 'Verrouiller en file d’attente pour $model ⁇  l’appareil ne l’a pas encore confirmé.';
  }

  @override
  String get familyMapCommandFailed =>
      'Impossible d’envoyer la commande. Vérifiez votre connexion et réessayez.';

  @override
  String get familyMapNoChildren => 'Pas d’enfants à montrer';

  @override
  String get familyMapEnterLabel => 'Entrez une étiquette';

  @override
  String familyMapGeofenceAdded(String name) {
    return 'Geofence \"$name\" ajouté';
  }

  @override
  String get familyMapChild => 'Enfant';

  @override
  String get familyMapLabelField => 'Étiquette (p. ex. école)';

  @override
  String familyMapRadius(int meters) {
    return 'Rayon: $meters m';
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
  String get acknowledgeTooltip => 'Reconnaître';

  @override
  String ageRating(String rating) {
    return 'Classification d’âge: $rating';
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
  String get commandClearSos => 'Effacer SOS';

  @override
  String get commandPauseDevice => 'Mettre l’appareil en pause';

  @override
  String get commandResumeDevice => 'Réactiver l’appareil';

  @override
  String get commandPausingDevice => 'Pause...';

  @override
  String get commandResumingDevice => 'Reprise...';

  @override
  String get commandPauseInternet => 'Suspendre l’accès à Internet';

  @override
  String get commandResumeInternet => 'Rétablir l’accès à Internet';

  @override
  String get scopeThisDevice => 'Cet appareil';

  @override
  String get scopeAllDevices => 'Tous les appareils jumelés';

  @override
  String get deviceControlPending => 'En attente de cet appareil';

  @override
  String get deviceControlFailed =>
      'Cet appareil n’a pas pu appliquer la modification';

  @override
  String get commandBonusTime => 'Temps bonus';

  @override
  String get commandWindDown => 'Wind down';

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
      'Livré – en attente de confirmation de l’appareil';

  @override
  String get statusFailed => 'Échec sur l’appareil';

  @override
  String get statusExpired => 'Expiré avant la livraison';

  @override
  String get statusPending => 'En attente - en attente de l’appareil';

  @override
  String get alertsTitle => 'Alertes';

  @override
  String get noAlertsYet => 'Pas encore d’alertes';

  @override
  String get alertsMarkAllRead => 'Marquer tout comme lu';

  @override
  String alertsMarkAllReadFor(String name) {
    return 'Marquez tout comme lu pour $name';
  }

  @override
  String get alertsDismissAll => 'Relâchez tout';

  @override
  String alertsDismissAllFor(String name) {
    return 'Tout rejeter pour $name';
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
      'Impossible de rejeter l’alerte. Vérifiez votre connexion et réessayez.';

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
  String get allowedSnack => 'Autorisé';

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
  String get alertCategoryAiConcern => 'Concernant le contenu';

  @override
  String get alertCategoryCyberbullying => 'Intimidation';

  @override
  String get alertCategorySelfHarm => 'Automutilation';

  @override
  String get alertCategoryGrooming => 'Sollicitation à des fins sexuelles';

  @override
  String get alertCategoryTamper => 'Protection';

  @override
  String get alertCategoryVpnDetected => 'VPN';

  @override
  String get alertCategoryInstallRequest =>
      'Demande d’installation d’application';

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
  String get bedtime => 'Couchage';

  @override
  String get starts => 'Démarre';

  @override
  String get ends => 'Fins';

  @override
  String get schoolHours => 'Heures d’école';

  @override
  String blockedNowBy(String reason, String time) {
    return 'Bloqué maintenant par $reason (jusqu’à $time)';
  }

  @override
  String get weekdayMon => 'Mon';

  @override
  String get weekdayTue => 'mar.';

  @override
  String get weekdayWed => 'Mon';

  @override
  String get weekdayThu => 'Jeu';

  @override
  String get weekdayFri => 'Ven.';

  @override
  String get weekdaySat => 'Sat';

  @override
  String get weekdaySun => 'Sun';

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
  String get categoryGambling => 'Jeu';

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
  String get categorySocialMediaNsfw => 'Médias sociaux NSFW';

  @override
  String get categoryChatRandom => 'Discussion aléatoire';

  @override
  String get categoryProxiesVpn => 'Proxies & VPN';

  @override
  String get categoryWarez => 'Piratage';

  @override
  String get categoryAiChatbots => 'chatbots IA';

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
  String get youtubeRestrictedMode => 'YouTube Mode restreint';

  @override
  String get youtubeRestrictedDesc =>
      'Cacher la plupart des vidéos matures. Le propre filtre de YouTube en manque, alors pour être sûr, bloquez YouTube ou définissez une limite de temps dans les applications.';

  @override
  String get strict => 'Strict';

  @override
  String get moderate => 'Modéré';

  @override
  String get off => 'Off';

  @override
  String get alwaysAllowed => 'Toujours autorisé';

  @override
  String get alwaysAllowedDesc =>
      'Ces applications restent ouvertes pendant le coucher, l’heure de l’école, la pause et les routines.';

  @override
  String get addPaymentApp => 'Ajouter un compte';

  @override
  String get bedtimeBlocksPayments =>
      'Si votre famille en a besoin la nuit, ajoutez-le à Toujours autorisé ci-dessous.';

  @override
  String get noAlwaysAllowedApps => 'Pas encore d’apps autorisées';

  @override
  String get addApp => 'Ajouter une application';

  @override
  String get addAppRule => 'Ajouter une règle d’application';

  @override
  String get chooseInstalledApp =>
      'Choisissez parmi les applications de l’enfant';

  @override
  String get installedAppsTitle => 'Applications installées';

  @override
  String get searchApps => 'Rechercher des applications';

  @override
  String get showSystemApps => 'Afficher les applications système';

  @override
  String get alreadyRuled => 'Déjà gouverné';

  @override
  String get essentialAppRow =>
      'Toujours autorisé (nécessaire pour les appels et la sécurité)';

  @override
  String get installedAppsEmpty => 'Aucune application n’a encore été signalée';

  @override
  String get installedAppsEmptyHint =>
      'La liste s’affiche après le prochain enregistrement de l’appareil enfant (jusqu’à 15 minutes).';

  @override
  String get appPickerIosEmptyTitle => 'Aucune app choisie pour le moment';

  @override
  String appPickerIosEmptyBody(Object child) {
    return 'Ouvrez OSRA sur l’iPhone de $child et choisissez les applications que vous souhaitez gérer. Elles apparaîtront ici.';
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
  String get appNamePendingRemove => 'Le nom n’est pas encore disponible.';

  @override
  String installedAppsTruncated(int count) {
    return 'Afficher les premières applications $count.';
  }

  @override
  String get addAlwaysAllowedTitle =>
      'Ajouter une application toujours autorisée';

  @override
  String get appNameLabel => 'Nom de l’application';

  @override
  String get packageIdLabel =>
      'Identifiant du paquet (par ex. com.example.app)';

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
    return 'Démarrer $time';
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
  String get appUsage => 'Utilisation de l’application';

  @override
  String totalAverage(int total, int avg) {
    return '$total min au total · $avg min/jour en moyenne';
  }

  @override
  String chartLegendRow(String app, int minutes) {
    return '$app: $minutes min';
  }

  @override
  String get noAppUsage => 'Aucune utilisation de l’application enregistrée';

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
      'La recherche sur YouTube est forcée à SafeSearch';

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
    return '${days}d';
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
    return 'Seuls les jours $returned du $requested demandés ont été retournés; montrant ces jours tels quels.';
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
    return 'Afficher les dernières visites $limit ⁇  augmentez la limite pour en voir plus.';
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
      'Générez un nouveau code pour continuer à appairer.';

  @override
  String pairingQrSemantics(String code) {
    return 'Code QR d’appariement pour $code';
  }

  @override
  String expiresIn(String time) {
    return 'Expire dans $time';
  }

  @override
  String get regenerate => 'Regenerate';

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
      'Le serveur n’a pas retourné de code d’appariement utilisable. Essayez Regenerate.';

  @override
  String get pairCreateError =>
      'Impossible de créer un code d’appariement. Vérifiez la connexion et réessayez.';

  @override
  String get pairConsentError =>
      'Le serveur a besoin du consentement parental pour cet enfant avant de pouvoir créer un code d’appairage. Revenez en arrière et ajoutez l’enfant à nouveau, puis réessayez.';

  @override
  String get pairClaimTitle => 'Un appareil demande à rejoindre';

  @override
  String pairClaimBody(String device) {
    return '$device veut être jumelé. Autorisez-le seulement si c’est le téléphone devant vous.';
  }

  @override
  String get pairClaimDeny => 'Refuser';

  @override
  String get pairClaimAllowed =>
      'Autorisé. Le téléphone est en train de terminer le jumelage...';

  @override
  String pairClaimPaired(String device) {
    return '$device est jumelé.';
  }

  @override
  String get pairClaimDenied =>
      'Faites un nouveau code pour coupler un téléphone.';

  @override
  String get pairClaimError => ' ⁇ a n’a pas marché.';

  @override
  String get pairClaimDataCleared =>
      'Les données de OSRA ont été effacées sur ce téléphone, il a donc perdu sa protection. Autoriser seulement si vous vous y attendiez.';

  @override
  String get appearanceTitle => 'Apparence';

  @override
  String get themeLabel => 'Thème';

  @override
  String get appearanceDesc =>
      'Le système suit cet appareil. Light ou Dark ne le remplace que pour OSRA.';

  @override
  String followingDevice(String mode) {
    return 'En suivant l’appareil (actuellement $mode).';
  }

  @override
  String get lightAlwaysOn => 'Le thème de la lumière est toujours allumé.';

  @override
  String get darkAlwaysOn => 'Le thème sombre est toujours là.';

  @override
  String get languageLabel => 'Langue';

  @override
  String get languageDesc =>
      'Le système suit cet appareil. L’anglais ou l’arabe l’a supplanté pour OSRA seulement.';

  @override
  String followingLanguage(String language) {
    return 'En suivant l’appareil (actuellement $language).';
  }

  @override
  String get englishAlwaysOn => 'L’anglais est toujours en marche.';

  @override
  String get arabicAlwaysOn => 'L’arabe est toujours en place.';

  @override
  String get monitoring => 'Suivi';

  @override
  String get monitoringSaved => 'Surveillance sauvegardée';

  @override
  String get saveFailed =>
      'Impossible d’enregistrer les modifications. Vérifiez votre connexion et réessayez.';

  @override
  String get saveFailedServer =>
      'Impossible d’enregistrer vos modifications. Vos modifications sont toujours là ⁇  réessayez.';

  @override
  String get saveMonitoring => 'Enregistrer la surveillance';

  @override
  String get concerns => 'Préoccupations';

  @override
  String get flagVoteQuestion => 'Est-ce que OSRA a raison de signaler cela ?';

  @override
  String get flagVoteConcerning => 'Concernant';

  @override
  String get flagVoteNotConcerning => 'Sans objet';

  @override
  String get flagVoteHelp =>
      'Votre réponse aide OSRA à mieux vérifier les messages.';

  @override
  String get flagVoteThanks => 'Merci, noté';

  @override
  String flagVoteBy(String name, String vote) {
    return '$name: $vote';
  }

  @override
  String get flagVoteA11yConcerning => 'Marquer comme concernant';

  @override
  String get flagVoteA11yNotConcerning => 'Marquer comme non concernant';

  @override
  String get flagVoteClear => 'Vote clair';

  @override
  String get flagVoteCleared => 'Vote autorisé';

  @override
  String get flagVoteA11yClear => 'Effacer votre vote sur ce message';

  @override
  String get vaultTrustCopy =>
      'Les extraits voyagent sur une connexion cryptée et sont stockés cryptés sur les serveurs de OSRA.';

  @override
  String get noConcernsDetected => 'Aucun problème détecté';

  @override
  String get unknownContact => 'Contact inconnu';

  @override
  String get unknownApp => 'App inconnue';

  @override
  String get noPreviewAvailable => 'Aucun aperçu disponible';

  @override
  String get viewInDecryptionVault => 'Voir dans Decryption Vault';

  @override
  String get socialMessage => 'Message social';

  @override
  String get callsAndTexts => 'Appels & SMS';

  @override
  String get iosNoCallMonitoring =>
      'iOS ne prend pas en charge les appels téléphoniques ou la surveillance de texte.';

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
  String get trustedContacts => 'Des contacts de confiance';

  @override
  String get trustedContactsDesc =>
      'Les chiffres ici ne soulèvent jamais de préoccupations sociales.';

  @override
  String get phoneNumberLabel => 'Numéro de téléphone';

  @override
  String get saveAllowlist => 'Enregistrer la liste d’autorisation';

  @override
  String get allowlistSaved => 'Autoriser enregistré';

  @override
  String get relativeJustNow => 'tout à l’heure';

  @override
  String relativeMinutesAgo(int count) {
    return 'Il y a ${count}m';
  }

  @override
  String relativeHoursAgo(int count) {
    return 'Il y a ${count}h';
  }

  @override
  String alertChildLabel(String name) {
    return 'Enfant: $name';
  }

  @override
  String relativeOverHoursAgo(int count) {
    return 'plus de ${count}h il y a';
  }

  @override
  String relativeDaysAgo(int count) {
    return '${count}d il y a';
  }

  @override
  String get decryptedVaultContent => 'Contenu de coffre-fort décrypté';

  @override
  String get encryptedFamilyVault => 'Coffre-fort familial crypté';

  @override
  String get vaultEncryptionDesc =>
      'Protégé par le cryptage AES-256-GCM. Décrypté à la demande pour les tuteurs authentifiés uniquement.';

  @override
  String get decryptedContent => 'Contenu décrypté';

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
      'Une commande n’est confirmée que lorsque l’appareil enfant fait un retour. Livré signifie que l’appareil l’a collecté ; il n’a pas confirmé qu’il s’est exécuté.';

  @override
  String get couldNotLoadCommandHistory =>
      'Impossible de charger l’historique des commandes. Vérifiez votre connexion et réessayez.';

  @override
  String createdEvent(String time) {
    return 'Créé $time';
  }

  @override
  String deliveredEvent(String time) {
    return 'Livré $time';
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
  String get mfaStatusOn => 'En';

  @override
  String get mfaStatusOff => 'Off';

  @override
  String get mfaSettingsStatusOn =>
      'La vérification en deux étapes est en cours.';

  @override
  String get mfaSettingsStatusOff =>
      'La vérification en deux étapes est désactivée.';

  @override
  String get mfaSettingsExplanation =>
      'Quand il est activé, la connexion nécessite un code de votre application d’authentification ainsi que votre mot de passe.';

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
      'La vérification en deux étapes est activée. Vos autres appareils ont été débranchés.';

  @override
  String get mfaReauthTitle => 'Confirmez que c’est vous';

  @override
  String get mfaReauthExplanation =>
      'Entrez votre mot de passe ou un code d’authentification actuel.';

  @override
  String get mfaReauthCode => 'Code d’authentification';

  @override
  String get mfaReauthRequired =>
      'Entrez votre mot de passe ou un code d’authentification actuel.';

  @override
  String get mfaReauthFailed => 'Ce mot de passe ou code n’a pas été accepté.';

  @override
  String get mfaEnrollTitle =>
      'Mettre en place une vérification en deux étapes';

  @override
  String get mfaEnrollIntro =>
      'Scannez ce code avec une application d’authentification, puis entrez le code à six chiffres qu’il affiche.';

  @override
  String get mfaEnrollManual =>
      'Impossible de numériser? Entrez cette clé dans l’application:';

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
      'Redémarrez l’installation à nouveau - aucun authentificateur n’est encore inscrit.';

  @override
  String get mfaSessionError =>
      'Votre session est terminée. Connectez-vous à nouveau et réessayez.';

  @override
  String get mfaRecoveryExpired =>
      'Cette session de récupération est terminée. Recommencer la récupération.';

  @override
  String get mfaTooManyAttempts =>
      'Trop de tentatives. Attendez une minute et réessayez.';

  @override
  String get mfaNetworkError =>
      'Impossible d’atteindre OSRA. Vérifiez votre connexion Internet et réessayez.';

  @override
  String get mfaRequestFailed => ' ⁇ a n’a pas marché.';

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
  String get mfaCodesLeaveTitle => 'Partir sans épargner ?';

  @override
  String get mfaCodesLeaveBody =>
      'Ces codes ne peuvent plus être affichés. Si vous partez maintenant, vous devrez générer un nouveau lot à partir des paramètres.';

  @override
  String get mfaCodesStay => 'Séjour';

  @override
  String get mfaCodesLeave => 'Partir quand même';

  @override
  String mfaCodesIssuedAt(String date) {
    return 'Créé $date';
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
      'Entrez l’e-mail, le mot de passe et un code de récupération inutilisé pour ce compte. Cela désactive la vérification en deux étapes afin que vous puissiez le configurer à nouveau.';

  @override
  String get mfaRecoveryCodeLabel => 'Code de récupération';

  @override
  String get mfaRecoveryCodeHint => 'XXXX-XXXX-XXXX-XXXX';

  @override
  String get mfaRecoverySubmit => 'Récupérer compte';

  @override
  String get mfaRecoveryInvalid =>
      'L’adresse e-mail, le mot de passe ou le code de récupération est incorrect.';

  @override
  String get mfaRecoveryNoToken =>
      'Le serveur n’a pas retourné de session de récupération. Réessayez.';

  @override
  String get mfaFieldsRequired =>
      'Remplir le courriel, le mot de passe et le code de récupération.';

  @override
  String get onboardingWelcomeTitle => 'Bienvenue à OSRA';

  @override
  String get onboardingWelcomeBody =>
      'Mettez en place une protection pour votre enfant en trois petites étapes. Cela prend environ cinq minutes.';

  @override
  String get onboardingGetStarted => 'Commencez';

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
      'Entrez le nom et l’année de naissance de votre enfant. Choisissez comment vous avez donné le consentement parental - le serveur nécessite le consentement avant qu’un enfant puisse être ajouté.';

  @override
  String get onboardingChildNameRequired => 'Entrez le nom de votre enfant.';

  @override
  String get onboardingBirthYearInvalid =>
      'Entrez une année de naissance entre 1900 et cette année.';

  @override
  String get onboardingAddChildContinue => 'Ajouter l’enfant et continuer';

  @override
  String get onboardingChildPrivacy =>
      'Le nom et l’année de naissance de votre enfant sont stockés sur le serveur de votre famille. Ils ne sont utilisés que pour la protection et les rapports.';

  @override
  String get onboardingExistingChildren =>
      'Votre compte a déjà des enfants. Continuez à appairer un appareil.';

  @override
  String get onboardingConsentRequired =>
      'Le consentement parental est nécessaire pour cet enfant. Vérifiez les informations de consentement et réessayez.';

  @override
  String get onboardingOwnerOnly =>
      'Seul le propriétaire de la famille peut ajouter un enfant. Connectez-vous avec le compte propriétaire ou demandez au propriétaire d’ajouter cet enfant.';

  @override
  String get onboardingChildInvalid =>
      'Le serveur ne pouvait pas ajouter cet enfant. Vérifiez le nom et l’année de naissance, puis réessayez.';

  @override
  String get onboardingChildFailed =>
      'Impossible d’ajouter votre enfant. Vérifiez votre connexion et réessayez.';

  @override
  String get onboardingLeaveTitle => 'Retourner pour vous connecter ?';

  @override
  String get onboardingLeaveBody =>
      'Vous serez déconnecté. Tout ce que vous avez déjà ajouté reste sur votre compte.';

  @override
  String get onboardingLeaveStay => 'Séjour';

  @override
  String get onboardingLeaveConfirm => 'Se déconnecter';

  @override
  String get onboardingPairTitle => 'Jumeler leur appareil';

  @override
  String onboardingPairIntro(String childName) {
    return 'Ouvrez OSRA sur le téléphone de $childName et choisissez Jumeler avec un code.';
  }

  @override
  String get onboardingPairSteps =>
      'Scannez ce code QR, ou tapez les six chiffres ci-dessous si l’appareil photo ne peut pas le scanner. Vous n’avez pas besoin de donner votre mot de passe à la personne qui tient le téléphone.';

  @override
  String get onboardingPairConfirm => 'Mon enfant a fini de s’accoupler';

  @override
  String get onboardingPairWaiting =>
      'Demandez à votre enfant de terminer sur son téléphone, puis appuyez à nouveau.';

  @override
  String get onboardingPairCheckFailed =>
      'Impossible de vérifier l’appariement. Vérifiez votre connexion et appuyez à nouveau.';

  @override
  String get onboardingPairLater => 'Configurer plus tard';

  @override
  String get onboardingPairLaterNote =>
      'Vous pouvez appairer à partir du tableau de bord lorsque le téléphone est prêt. La protection commence après l’appairage.';

  @override
  String pairingCodeSemantics(String code) {
    return 'Code d’appariement $code';
  }

  @override
  String get onboardingDoneStepTitle => 'Configuration';

  @override
  String get onboardingDoneTitle => 'Vous êtes tous prêts.';

  @override
  String get onboardingDoneBody =>
      'Votre enfant est ajouté et son appareil est jumelé. Ouvrez le tableau de bord pour voir son état.';

  @override
  String get onboardingDonePendingTitle => 'Un pas à gauche';

  @override
  String get onboardingDonePendingBody =>
      'Votre enfant est ajouté, mais son téléphone n’est pas encore jumelé. Vous pouvez l’associer à tout moment depuis le tableau de bord.';

  @override
  String get onboardingGoToDashboard => 'Aller au tableau de bord';

  @override
  String p06ProgressTitle(String childName) {
    return 'Terminer la configuration de l’appareil de $childName';
  }

  @override
  String p06ProgressCount(String confirmed, String total) {
    return '$confirmed de $total confirmé';
  }

  @override
  String get p06ConfirmedOnPhone => 'Confirmé';

  @override
  String get p06WaitingForPhone => 'Attente';

  @override
  String get p06ShowMeHow => 'Montrez-moi comment';

  @override
  String p06GuideTitle(String childName) {
    return 'Terminez ces étapes sur l’appareil de $childName';
  }

  @override
  String p06GuideBody(String childName) {
    return 'Ouvrez OSRA sur l’appareil de $childName et autorisez-y chaque élément. Cet écran se met à jour lui-même au fur et à mesure que chacun est confirmé.';
  }

  @override
  String get p06BatteryWarning =>
      'Ce téléphone peut arrêter OSRA pour économiser de la batterie. Autoriser OSRA à fonctionner en arrière-plan.';

  @override
  String p06AdminWarning(String childName) {
    return 'Le compte $childName sur cet ordinateur est un administrateur, il peut donc désactiver OSRA. Utilisez un compte standard pour une protection complète.';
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
  String get onboardingPairNow => 'Paire maintenant';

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
      'Confirmez la méthode utilisée pour vérifier que vous êtes le parent ou le représentant légal de cet enfant.';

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
      'Les règles enregistrées restent, mais ne sont pas appliquées tant que le consentement n’est pas à nouveau accordé.';

  @override
  String get consentRevokeKeepsSafe =>
      'Vous pouvez toujours déverrouiller l’appareil de votre enfant et mettre fin à la pause après avoir retiré votre consentement.';

  @override
  String get consentRevokeDataTitle =>
      'Qu’advient-il des données déjà collectées';

  @override
  String get consentRevokeDataRetained =>
      'Les rapports, les alertes et l’historique de localisation déjà collectés restent dans votre compte familial.';

  @override
  String get consentRevokeDataRetention =>
      'Les données de localisation brutes sont supprimées par le travail de rétention après 30 jours par défaut; les données brutes de l’application, du Web et du chat après 90 jours. Les résumés d’utilisation sont conservés pendant 365 jours. Les alertes sont conservées jusqu’à ce que les données de l’enfant soient effacées.';

  @override
  String get consentRevokeDataErase =>
      'La suppression du profil de votre enfant est une action distincte qui supprime toutes ses données immédiatement. Cela ne fait pas partie du retrait du consentement.';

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
  String get consentRevokeBusy => 'En savoir plus...';

  @override
  String get consentRevokeFailed =>
      'Impossible de retirer votre consentement. Rien n’a été changé. Vérifiez votre connexion et réessayez.';

  @override
  String get consentRevokeForbidden =>
      'Seul le propriétaire familial peut retirer son consentement. Rien n’a été changé.';

  @override
  String get consentRevokeDone => 'La surveillance est suspendue.';

  @override
  String get consentRevokeNoActive =>
      'Il n’y avait pas d’enregistrement de consentement actif.';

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
  String get searchSafetyTitle => 'Rechercher la sécurité';

  @override
  String get searchSafetyLoadFailed =>
      'Impossible de charger l’activité de recherche. Vérifiez votre connexion et réessayez.';

  @override
  String get searchSafetyEmptyTitle => 'Aucune recherche signalée détectée';

  @override
  String get searchSafetyEmptyBody =>
      'L’application SafeSearch et l’inspection du contenu sont actives sur tous les navigateurs et applications pris en charge.';

  @override
  String get searchSafetyVaultNotice =>
      'Les requêtes de recherche sont analysées pour des raisons de sécurité. Les correspondances de haute sévérité sont enregistrées dans le coffre-fort familial crypté.';

  @override
  String searchSafetyFlaggedCount(int count) {
    return 'Recherches marquées ($count)';
  }

  @override
  String get searchSafetyEngineFallback => 'Rechercher';

  @override
  String get searchSafetyEmptyQuery => '(Requête vide)';

  @override
  String get searchSafetyViewVault => 'Voir les détails de la voûte';

  @override
  String searchSafetyVaultTitle(String query) {
    return 'Recherche : \"$query\"';
  }

  @override
  String get digestPrefsTitle => 'Préférences du résumé';

  @override
  String get digestPrefsLoadFailed =>
      'Impossible de charger les paramètres de condensé. Vérifiez votre connexion et réessayez.';

  @override
  String get digestPrefsDailyTitle => 'Email digest';

  @override
  String get digestPrefsDailyBody => 'Un petit résumé chaque soir';

  @override
  String get digestPrefsWeeklyTitle => 'Email hebdomadaire condensé';

  @override
  String get digestPrefsWeeklyBody =>
      'Un résumé plus approfondi une fois par semaine';

  @override
  String get digestPrefsPushTitle => 'Notifications push';

  @override
  String get digestPrefsPushBody =>
      'Alertes critiques en tant que messages push';

  @override
  String get digestPrefsEmailsLabel => 'E-mails condensés';

  @override
  String get digestPrefsEmailsHelper => 'Pour le résumé';

  @override
  String get digestPrefsAddEmail => 'Ajouter un courriel';

  @override
  String get digestPrefsConfirmationSent =>
      'Confirmation envoyée - cette adresse ne reçoit pas de condensé jusqu’à ce qu’elle soit confirmée';

  @override
  String get digestPrefsNotSent =>
      'Non envoyé. Sauvegarder à nouveau pour réessayer.';

  @override
  String get digestPrefsConfirmationLimited =>
      'Pas encore envoyé: trop de confirmations attendent. Réessayez demain.';

  @override
  String get digestPrefsTimezoneTitle =>
      'Fuseau horaire Digest (heure locale d’envoi)';

  @override
  String get digestPrefsTimezoneLabel => 'Fuseau horaire';

  @override
  String get digestPrefsTimezoneLoading => 'Chargement...';

  @override
  String get digestPrefsSendHour =>
      'Le condensé est envoyé à l’heure indiquée ci-dessous, dans votre fuseau horaire local.';

  @override
  String get digestPrefsSavingSuffix => 'enregistrer...';

  @override
  String get digestPrefsSaving => 'Enregistrer...';

  @override
  String get digestPrefsSave => 'Enregistrer les préférences';

  @override
  String get digestPrefsRendering => 'Rendu...';

  @override
  String get digestPrefsSendNow => 'Envoyer le résumé de test maintenant';

  @override
  String get digestPrefsSaved => 'Préférences de résumé sauvegardées';

  @override
  String get digestPrefsSaveFailed =>
      'Impossible d’enregistrer les paramètres de condensé. Vérifiez votre connexion et réessayez.';

  @override
  String digestPrefsTimezoneSet(String zone) {
    return 'Fuseau horaire du récapitulatif : $zone';
  }

  @override
  String get digestPrefsTimezoneFailed =>
      'Impossible de mettre à jour le fuseau horaire. Vérifiez votre connexion et réessayez.';

  @override
  String get digestPrefsTestTitle => 'Essais de digestion';

  @override
  String get digestPrefsClose => 'Fermer';

  @override
  String get digestPrefsSendFailed =>
      'Impossible d’envoyer le résumé du test. Vérifiez votre connexion et réessayez.';

  @override
  String get digestPrefsNoDigests => 'Aucun digest généré';

  @override
  String get digestPrefsChildFallback => 'Enfant';

  @override
  String get mfaResetTitle => 'Réinitialiser la vérification en deux étapes';

  @override
  String get mfaResetIntro =>
      'Utilisez-le uniquement si vous avez perdu votre authentificateur et chaque code de récupération. Vous aurez besoin de votre mot de passe de compte et de l’accès à l’e-mail de ce compte, et l’un d’eux: un code affiché sur le téléphone de votre enfant, ou un autre propriétaire ou co-parent qui approuve à partir de leur application. Ensuite, il y a une attente de 72 heures avant que la vérification en deux étapes soit réinitialisée.';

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
      'Ce compte n’a pas de témoin familial : pas d’appareil enfant jumelé et pas d’autre propriétaire ou co-parent. Sans un, la vérification en deux étapes ne peut pas être réinitialisée. Si le téléphone de l’enfant n’est plus jumelé, vous pouvez créer un nouveau compte avec une autre adresse e-mail.';

  @override
  String get mfaResetAlreadyPending =>
      'Une réinitialisation de ce compte est déjà dans son attente de 72 heures et ne peut pas être remplacée. Terminez-en un, ou annulez-le avec le lien dans son e-mail.';

  @override
  String get mfaResetLimitReached =>
      'Vous pouvez demander au plus trois réinitialisations en 30 jours. Ce compte les a toutes utilisées pour le moment.';

  @override
  String get mfaResetLinkExpired => 'Ce lien a expiré ou a déjà été utilisé.';

  @override
  String get mfaResetEntry =>
      'Pas de code de récupération? Demander une réinitialisation';

  @override
  String get mfaResetSettingsEntry =>
      'Vous avez perdu votre authentificateur et vos codes de récupération ?';

  @override
  String get mfaResetSetupNote =>
      'Si vous perdez l’authentificateur et chacun de ces codes, vous ne pouvez revenir qu’avec un témoin familial: un appareil pour enfant jumelé ou un autre propriétaire ou co-parent.';

  @override
  String get mfaResetWaitingTitle => 'Réinitialiser en cours';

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
      'Entrez le code du téléphone de votre enfant';

  @override
  String get mfaResetStageWitnessBody =>
      'Le code est de 8 chiffres et est valable 10 minutes.';

  @override
  String mfaResetCodeExpires(String time) {
    return 'Le code est valide jusqu’à $time.';
  }

  @override
  String mfaResetAwaitingCoParent(String time) {
    return 'En attente de l’approbation d’un autre parent de votre famille, par $time.';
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
      'Ce lien ou code est épuisé. Une nouvelle requête remplace celle-ci.';

  @override
  String get mfaResetFinish => 'Terminer la réinitialisation';

  @override
  String get mfaResetCancelKeep => 'Continuez à attendre';

  @override
  String get mfaResetRequestNotFound => 'Cette demande n’existe plus.';

  @override
  String get mfaResetRequestNotOpen =>
      'Cette demande n’est plus ouverte. Recommencer depuis le début.';

  @override
  String get mfaResetRequestExpired =>
      'Cette demande a expiré. Recommencer depuis le début.';

  @override
  String get mfaResetRequestCompleted => 'Cette demande a déjà été complétée.';

  @override
  String get mfaResetRequestCancelled => 'Cette demande a été annulée.';

  @override
  String get mfaResetWitnessRequired =>
      'La personne de confiance n’a pas encore terminé la vérification.';

  @override
  String get mfaResetWindowOpen =>
      'L’attente n’est pas encore terminée. Rien n’a changé.';

  @override
  String get mfaResetWitnessDispatchFailed =>
      'Le code n’a pas pu être envoyé au téléphone de votre enfant. Demander une réinitialisation dans un instant.';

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
      'Trop de codes erronés. Cette requête est terminée; recommencez depuis le début.';

  @override
  String get mfaResetApproveTitle =>
      'Approuver une demande de réinitialisation';

  @override
  String get mfaResetApproveIntro =>
      'Un autre parent de votre famille a demandé de réinitialiser sa vérification en deux étapes après avoir perdu son authentificateur et ses codes de récupération. L’approbation commence une attente de 72 heures. Une connexion par ce parent pendant l’attente annule la demande.';

  @override
  String get mfaResetApproveAction => 'Approuver';

  @override
  String get mfaResetDeclineAction => 'Déclin';

  @override
  String get mfaResetDeclineTitle => 'Refuser cette demande ?';

  @override
  String get mfaResetDeclineBody =>
      'La réinitialisation ne se produira pas et la vérification en deux étapes reste telle quelle.';

  @override
  String get mfaResetDeclineConfirm => 'Demande de refus';

  @override
  String get mfaResetApproved => 'Approuvé. L’attente de 72 heures a commencé.';

  @override
  String get mfaResetDeclined => 'La demande a été annulée.';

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
    return '$name ($role) a demandé de réinitialiser sa vérification en deux étapes après avoir perdu son authentificateur et ses codes de récupération. L’approbation commence une attente de 72 heures. Une connexion par $name pendant l’attente annule la demande.';
  }

  @override
  String get mfaResetApproveAlready =>
      'Cette demande a déjà son témoin. L’attente de 72 heures est en cours; vous pouvez toujours refuser d’annuler.';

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
      'Réinitialiser les demandes qui vous attendent';

  @override
  String mfaResetPendingBanner(String name, String role) {
    return '$name ($role) a demandé de réinitialiser leur vérification en deux étapes.';
  }

  @override
  String get mfaResetPendingReview => 'Réexamen';

  @override
  String mfaResetPendingMore(int count) {
    return 'et $count plus';
  }

  @override
  String mfaResetPendingAlreadyWaiting(String role) {
    return '$role : la personne de confiance a confirmé. Le délai de 72 heures est en cours.';
  }

  @override
  String get mfaResetResumeTitle => 'Continuez votre réinitialisation';

  @override
  String get mfaResetResumeBody =>
      'Une demande de réinitialisation de ce téléphone est toujours en dossier. Entrez votre mot de passe de compte pour voir où il se trouve. Le mot de passe est utilisé uniquement pour cette vérification et n’est pas enregistré.';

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
      'Cette demande a expiré avant d’avoir fini, donc rien n’a été changé. Démarrez une nouvelle demande lorsque vous êtes prêt.';

  @override
  String get mfaResetTerminalTooManyAttempts =>
      'Cinq codes erronés ont mis fin à cette demande, donc rien n’a été changé. Demandez à l’enfant dont le téléphone affiche le code avec vous, puis démarrez une nouvelle demande.';

  @override
  String get mfaResetTerminalCompleted =>
      'Cette réinitialisation est terminée. Connectez-vous avec votre nouvel authentificateur ; si vous ne l’avez pas encore configuré, faites-le d’abord.';

  @override
  String get mfaResetTerminalNotFound =>
      'Cette requête n’existe plus, donc rien n’a été changé. Recommencer depuis le début.';

  @override
  String get mfaResetTerminalUnknown =>
      'Cette requête ne peut pas continuer et rien n’a été changé. Lancer une nouvelle requête.';

  @override
  String get mfaResetStageWitnessTitleResumed => 'Attendre l’étape du témoin';

  @override
  String get mfaResetStageWitnessBodyResumed =>
      'Si un code à 8 chiffres est affiché sur le téléphone de votre enfant, entrez-le ci-dessous. Si un autre propriétaire ou co-parent approuve à la place, il doit le faire à partir de son application; cette demande se poursuit lorsque cela se produit.';

  @override
  String get digestPrefsSendHourLabel => 'Envoyer l’heure';

  @override
  String get alertTitleSos => 'SOS pressé';

  @override
  String get alertTitleBlockedSite => 'Site bloqué tenté';

  @override
  String blockedSiteDomainLine(String domain) {
    return 'Site : $domain';
  }

  @override
  String get blockedSiteNamesNotCollected =>
      'Les noms de sites ne sont pas encore collectés, donc seul le bloc est affiché.';

  @override
  String get alertTitleDailyLimit => 'Limite quotidienne atteinte';

  @override
  String get alertTitleAppBlocked => 'App bloquée';

  @override
  String get alertTitleGeofence => 'Alerte de lieu';

  @override
  String get alertTitleAiConcern => 'Concernant le contenu';

  @override
  String get alertTitleCyberbullying => 'Cyberintimidation possible';

  @override
  String get alertTitleSelfHarm => 'Risque possible d’automutilation';

  @override
  String get alertTitleGrooming =>
      'Sollicitation à des fins sexuelles possible';

  @override
  String get alertTitleTamper => 'Protection falsifiée';

  @override
  String get alertTitleBlockBypass => 'Une application a fait le tour du bloc';

  @override
  String get alertCallBypassNote =>
      'L’application d’appel a été bloquée, mais son appel a continué à passer sous l’écran de bloc. OSRA ne peut pas mettre fin à l’appel d’une autre application, donc l’écran reste bloqué jusqu’à la fin de l’appel.';

  @override
  String get alertTitleDataCleared =>
      'Les données de OSRA ont été effacées sur un téléphone';

  @override
  String get alertTitleAppUninstalled => 'OSRA a été désinstallé';

  @override
  String get alertTitleProtectionRemovedForUninstall =>
      'Protection OSRA désactivée';

  @override
  String get alertTitleVpnDetected => 'VPN détecté';

  @override
  String get alertTitleInstallRequest => 'Demande d’installation d’application';

  @override
  String get alertTitleUnknownContact => 'Contact inconnu';

  @override
  String get alertTitleGeneric => 'Alerte';

  @override
  String get alertPushBodyGeneric =>
      'Ouvrez OSRA pour voir les détails. Protégez votre famille en tout temps.';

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
      one: 'Dernière position : $coords, il y a plus de 1 heure',
    );
    return '$_temp0';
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
          'Position relevée il y a plus de 1 heure. Touchez pour l’afficher sur la carte.',
    );
    return '$_temp0';
  }

  @override
  String alertLocationAccuracy(int m) {
    return 'précision à propos de $m m';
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
  String get riskCyberbullying => 'Cyberintimidation';

  @override
  String get riskGrooming => 'Sollicitation à des fins sexuelles';

  @override
  String get riskViolence => 'Violence';

  @override
  String get riskHateSpeech => 'Discours de haine';

  @override
  String get riskAiConcern => 'Concernant le contenu';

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
      'Ce téléphone dispose d’un autre espace. OSRA peut ne pas atteindre les applications à l’intérieur.';

  @override
  String get phoneSetupTitle => 'Configuration du téléphone';

  @override
  String get phoneSetupNeverReported =>
      'Ce téléphone n’a pas encore rapporté ce qu’il peut faire.';

  @override
  String phoneSetupReported(Object age) {
    return 'Rapporté $age';
  }

  @override
  String phoneSetupStale(Object age) {
    return 'Dernière mise à jour il y a $age. Le téléphone n’a peut-être pas encore pris en compte les changements.';
  }

  @override
  String get phoneSetupFixList => 'Ce qu’il faut réparer sur le téléphone';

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
  String get phoneSetupFeaturePauseScreen => 'Pause écran';

  @override
  String get phoneSetupFeatureAppBlocking => 'Blocage des applications';

  @override
  String get phoneSetupFeatureScreenTime => 'Temps d’écran';

  @override
  String get phoneSetupFeatureWebFilter => 'Filtre Web';

  @override
  String get phoneSetupFeaturePauseInternet => 'Pause internet';

  @override
  String get phoneSetupFeatureLocation => 'Emplacement';

  @override
  String get phoneSetupFeatureUninstallGuard => 'Désinstaller la protection';

  @override
  String get phoneSetupFeatureNotificationScan => 'Scan des notifications';

  @override
  String get phoneSetupFeatureCallSmsLog => 'Appels et textos';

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
  String get grantUsageAccess => 'Accès à l’utilisation';

  @override
  String get grantOverlay => 'Afficher sur d’autres apps';

  @override
  String get grantDeviceAdmin => 'admin périphérique';

  @override
  String get grantWebFilter => 'Filtre Web';

  @override
  String get grantLocation => 'Localisation (permettre tout le temps)';

  @override
  String get grantPrivateDns => 'DNS privé';

  @override
  String get grantBattery => 'Batterie: sans restriction';

  @override
  String get grantUsbDebugging => 'Débogage USB';

  @override
  String get grantInstallUpdates =>
      'Autoriser OSRA à installer ses mises à jour';

  @override
  String get phoneSetupUpdateStale =>
      'Ce téléphone n’a pas pu vérifier la dernière mise à jour de OSRA.';

  @override
  String get grantNotificationListener => 'Accès aux notifications';

  @override
  String get grantFullScreenIntent => 'Alertes plein écran';

  @override
  String get grantFamilyControls => 'Temps d’écran (Contrôles de famille)';

  @override
  String get grantBackgroundRefresh => 'Actualisation de l’application de fond';

  @override
  String get appGroupsTitle => 'Groupes d’applications sur cet iPhone';

  @override
  String get appsTabAndroidHeading => 'Applications Android';

  @override
  String get appsTabIphoneHeading => 'Applications iPhone';

  @override
  String get appGroupsEditorNote =>
      'Les règles de cet écran s’appliquent uniquement aux applications Android.';

  @override
  String get appGroupsBlockOnlyAdds =>
      'Éteindre cet interrupteur ne lève pas un bloc défini sur l’iPhone lui-même.';

  @override
  String appGroupsCounts(Object apps, Object categories, Object sites) {
    return 'Applications $apps  ⁇  Catégories $categories  ⁇  Sites Web $sites';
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
      'Sur l’iPhone, cette application est masquée au lieu d’afficher l’écran OSRA.';

  @override
  String get alertTitleRing => 'Anneau téléphonique';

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
      'L’anneau a été arrêté sur le téléphone avec le code PIN parent.';

  @override
  String get alertBodyRingParentStopped =>
      'Un parent a arrêté la sonnerie de l’application OSRA.';

  @override
  String get alertBodyRingTimedOut =>
      'La bague s’est terminée toute seule au bout de 5 minutes.';

  @override
  String get alertBodyRingAfterRestart =>
      'La sonnerie s’est terminée après le redémarrage du téléphone.';

  @override
  String get commandRefusedRingUnsupportedOs =>
      'Cet iPhone ne peut pas encore sonner. Il a besoin d’iOS 26 ou version ultérieure.';

  @override
  String commandRefusedRingAlarmPermission(String device) {
    return '$device n’a pas sonné: la sonnerie est désactivée sur cet appareil. Demandez à votre enfant d’ouvrir OSRA là-bas et d’allumer la sonnerie dans Paramètres.';
  }

  @override
  String get webSiteNamesOnlyNote =>
      'Noms des sites et services en ligne auxquels ce téléphone est connecté, pas les pages ouvertes. Conservé pendant 90 jours.';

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
      'Si vous définissez une adresse de serveur, vérifiez-la également.';

  @override
  String get errorServerUnavailable =>
      'OSRA ne répond pas pour le moment. Réessayez dans quelques minutes.';

  @override
  String get errorSomethingWentWrong => 'Quelque chose ne va pas.';

  @override
  String get authSignInFailed => 'Quelque chose ne va pas.';

  @override
  String get authMfaReenrollRequired =>
      'La vérification en deux étapes a été réinitialisée mais n’a pas été terminée. Ouvrez \"Lost your authenticator?\" si vous avez toujours l’écran de configuration ouvert; sinon contactez le support.';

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
  String get alertCategoryDeviceRestarted => 'Redémarrage du périphérique';

  @override
  String alertAtTime(String time) {
    return 'chez $time';
  }

  @override
  String alertYesterdayAtTime(String time) {
    return 'hier à $time';
  }

  @override
  String alertOnDateAtTime(String date, String time) {
    return 'sur $date sur $time';
  }

  @override
  String alertDetailSent(String when) {
    return 'Envoyé $when';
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
  String get alertTitleSocialConcern => 'Alerte de sécurité sociale';

  @override
  String get alertTitleGamingChat => 'Alerte de chat de jeu';

  @override
  String get alertCategorySocialConcern => 'Sécurité sociale';

  @override
  String get alertCategoryGamingChat => 'Chat de jeu';

  @override
  String socialAlertFlaggedInApp(String app) {
    return 'Marqué pour avis dans $app';
  }

  @override
  String get socialAlertOpenActivity => 'Activité sociale ouverte';

  @override
  String get socialAlertPreviewNoPermissionTitle =>
      'Prévisualisation non disponible pour votre compte';

  @override
  String get socialAlertPreviewNoPermissionBody =>
      'Demandez au propriétaire de la famille d’activer l’accès social pour afficher l’aperçu chiffré. Les détails des alertes et le guide de conversation restent disponibles ici.';

  @override
  String get socialAlertPreviewExpiredTitle =>
      'Ce produit n’est plus disponible';

  @override
  String get socialAlertPreviewExpiredBody =>
      'L’aperçu chiffré a expiré ou n’a pas été stocké pour cette alerte. Les détails de l’alerte et le guide de conversation restent enregistrés ici.';

  @override
  String get socialAlertUnavailableTitle => 'Alerte non disponible';

  @override
  String get socialAlertUnavailableBody =>
      'Cette alerte n’a pas pu être trouvée. Open Alerts to review recent activity.';

  @override
  String get socialAlertViewAll => 'Toutes les alertes';

  @override
  String get locationUpdatedJustNow => 'Mise à jour tout à l’heure';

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
  String get locationFindingAddress => 'Trouver une adresse...';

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
    return 'Tous ($count)';
  }

  @override
  String appsFilterBlocked(int count) {
    return 'Bloqué ($count)';
  }

  @override
  String appsFilterLimited(int count) {
    return 'Délais ($count)';
  }

  @override
  String get appsNoMatch => 'Aucune app ne correspond';

  @override
  String get appsSentToPhone => 'Envoyé au téléphone';

  @override
  String get appsNotYetOnIphone => 'Pas encore disponible sur iPhone';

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
  String get socialOff => 'Off';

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
      'OSRA ne signale que les messages. Il ne vous montre jamais tous les chats.';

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
    return 'Avec $contact';
  }

  @override
  String socialAlertLatestAt(String time) {
    return 'Dernier $time';
  }

  @override
  String get socialAlertUnknownContact => 'Un contact inconnu';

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
  String get alertTitleSetupIncomplete => 'Le téléphone a besoin d’attention';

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
    return 'OSRA a été réinstallé sur $model. Sa protection était désactivée jusqu’à ce qu’il soit jumelé à nouveau.';
  }

  @override
  String alertBodyAppUninstalled(String childName, String model) {
    return 'OSRA a été désinstallé de $childName’s $model.';
  }

  @override
  String get alertBodyProtectionRemovedForUninstall =>
      'Le code PIN parent a été utilisé pour désactiver la protection de OSRA sur l’appareil de votre enfant, de sorte que l’application peut maintenant être désinstallée. Si vous ou un autre parent ne l’avez pas fait, vérifiez l’appareil.';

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
    return '$child tapé \"Demander l’accès\" sur l’écran du bloc.';
  }

  @override
  String accessRequestBlockedBody(String child) {
    return '$child a essayé de l’ouvrir. Rien à faire.';
  }

  @override
  String get accessRequestAllow => 'Autoriser';

  @override
  String get accessRequestAllowing => 'Autoriser...';

  @override
  String get accessRequestKeepBlocked => 'Restez bloqué';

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
    return '$actor autorisé $app$timeSuffix';
  }

  @override
  String accessRequestKeptBlockedBy(
      String actor, String app, String timeSuffix) {
    return '$actor bloqué $app $timeSuffix';
  }

  @override
  String accessRequestAllowedByYou(String app, String timeSuffix) {
    return 'Vous avez autorisé $app$timeSuffix';
  }

  @override
  String accessRequestKeptBlockedByYou(String app, String timeSuffix) {
    return 'Vous avez bloqué $app$timeSuffix';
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
    return 'Permettre $app';
  }

  @override
  String accessRequestKeepBlockedLabel(String app) {
    return 'Gardez $app bloqué';
  }

  @override
  String get alertsOffBannerBody =>
      'Vous n’entendrez pas parler de messages urgents.';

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
      'Installez OSRA Kids sur le téléphone de l’enfant, puis scannez-le.';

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
    return 'En attendant le téléphone de $child...';
  }

  @override
  String get pairP05WaitingGeneric =>
      'En attendant le téléphone de l’enfant...';

  @override
  String get pairP05ConfirmDeviceTitle => 'Confirmer cet appareil ?';

  @override
  String pairP05ConfirmDeviceBody(String model) {
    return '$model veut se connecter. Confirmez pour le lier.';
  }

  @override
  String get pairP05ConfirmLink => 'Confirmer et lier';

  @override
  String get pairP05Decline => 'Déclin';

  @override
  String get pairP05Connected => 'Téléphone connecté.';

  @override
  String get pairP05SendInstallLink => 'Envoyer le lien d’installation';

  @override
  String get pairP05InstallLinkCopied =>
      'Installer le lien copié pour partager.';

  @override
  String get pairP05SkipForNow => 'Sautez pour l’instant';

  @override
  String timeRequestTitle(String child, int minutes) {
    return '$child a demandé $minutes plus de minutes aujourd’hui';
  }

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
  String timeRequestDeclinedBy(String actor) {
    return '$actor a déjà refusé cette demande';
  }

  @override
  String get timeRequestDeclinedByYou => 'Vous avez déjà refusé cette demande';

  @override
  String timeRequestDecidedAt(String time) {
    return 'Décidé $time';
  }

  @override
  String homeTimeRequestGrantedSnack(String child, int minutes) {
    return 'Donner $child $minutes plus de minutes';
  }

  @override
  String homeTimeRequestDeclinedSnack(String child) {
    return 'Refusé $child demande';
  }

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
    return 'Aide $child bloc $contact';
  }

  @override
  String p15HelpBlockGuideBody(String child, String app, String contact) {
    return 'Asseyez-vous avec $child et ouvrez $app ensemble pour bloquer $contact et couper leurs messages.';
  }

  @override
  String get p15AdjustLimits =>
      'Ajuster le temps d’écran et l’heure du coucher';

  @override
  String get p15ReviewAppRules => 'Revoir les règles de l’application';

  @override
  String get p15IphoneNotYet => 'Pas encore disponible sur iPhone';

  @override
  String get p14SegmentRequests => 'Demandes';

  @override
  String get p14LevelUrgent => 'Urgent';

  @override
  String get p14LevelCheckSoon => 'Vérifiez bientôt';

  @override
  String get p14LevelInfo => 'Info';

  @override
  String get p14FilterAll => 'Tous';

  @override
  String get p14NoRequestsYet => 'Aucune demande pour le moment';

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
  String get p12NotBlockingYet => 'Pas encore bloqué';

  @override
  String get p12IphoneBlockedSitesOnly =>
      'Sur iPhone, les sites que vous bloquez sont bloqués dans Safari et d’autres navigateurs. Catégories et SafeSearch ne sont pas encore disponibles sur iPhone.';

  @override
  String get p12AllowSite => 'Autoriser le site';

  @override
  String get p12RecentlyBlocked => 'Récemment bloqué';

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
  String get privacyRowExcerpts => 'Parties de message marquées';

  @override
  String get privacyRowAlerts => 'Alertes';

  @override
  String get privacyRowLocation => 'Historique des localisations';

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
  String get privacyCopyAction => 'Adresse électronique';

  @override
  String get privacyConsentTitle => 'Consentement pour chaque enfant';

  @override
  String get privacyConsentDesc => 'Réviser ou retirer, enfant par enfant';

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
      'Supprime toute la famille, y compris les données de chaque enfant, à la fois. Demande votre mot de passe.';

  @override
  String get privacyDeleteSelfTitle => 'Supprimer mon compte';

  @override
  String get privacyDeleteSelfDesc =>
      'Supprime uniquement votre propre compte. La famille continue.';

  @override
  String get privacyDeleteAction => 'Supprimer...';

  @override
  String get privacyLoadFailed =>
      'Impossible de charger ce qui est conservé. Vérifiez votre connexion et réessayez.';

  @override
  String get privacyLoadFailedServer => 'Je n’ai pas pu charger ça maintenant.';

  @override
  String get privacyRetry => 'Réessayez';

  @override
  String get homeTabHome => 'Sommaire';

  @override
  String get homeTabFamily => 'Parents';

  @override
  String get homeTabSettings => 'Paramètres';

  @override
  String get homeFilterAll => 'Tous';

  @override
  String get homeNeedsYou => 'Besoin de vous';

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
  String homeTimeLeft(String duration) {
    return 'Il reste $duration';
  }

  @override
  String homeOfLimit(String limit) {
    return 'de $limit';
  }

  @override
  String get homeSeenJustNow => 'Vu tout à l’heure';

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
  String get homeStateBedtime => 'Couchage';

  @override
  String get homeStateFreeTime => 'Temps libre';

  @override
  String get homeStateHomework => 'Les devoirs';

  @override
  String get homeStatePaused => 'Pause';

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
  String get homeBonusRestOfToday => 'Reste d’aujourd’hui';

  @override
  String get homeBonusRestOfTodayGranted =>
      'Pas de limite pour le reste d’aujourd’hui.';

  @override
  String get homePauseInternet => 'Pause internet';

  @override
  String get homeResumeInternet => 'Reprendre internet';

  @override
  String get homeLockAllDevices => 'Verrouillage';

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
      'Sur iPhone, Lock et Pause se terminent d’eux-mêmes après 24 heures. Verrouillez à nouveau si vous avez besoin de plus longtemps.';

  @override
  String get homeKeepBlocked => 'Restez bloqué';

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
      'Les données de votre famille ne sont jamais vendues.';

  @override
  String get p01PreviewScreenTimeValue => '1 h 20 min restant';

  @override
  String get p01PreviewBedtimeValue => '21:30 → 07:00';

  @override
  String get p01PreviewAppsValue => '2 bloqués';

  @override
  String get p01PreviewLocationValue => 'À l’école';

  @override
  String appsFilterAllowed(Object count) {
    return 'Autorisé ($count)';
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
  String get locationP13Directions => 'Directions';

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
  String get locationP13AlertsEnterLeave => 'Arriver & laisser des alertes';

  @override
  String get locationP13AlertsEnterOnly => 'Alerte arrivée';

  @override
  String get locationP13AlertsLeaveOnly => 'Laisser alerte';

  @override
  String get locationP13AlertsOff => 'Alertes off';

  @override
  String get locationP13NoLocationYet =>
      'Aucun emplacement n’a encore été signalé.';

  @override
  String get locationP13RingNotYetOnIphone =>
      'Pas encore disponible sur iPhone';

  @override
  String locationP13RadiusMeters(String meters) {
    return '$meters rayon';
  }

  @override
  String hoursMinutesShort(int hours, int minutes) {
    return '$hours h $minutes min';
  }

  @override
  String get insightsLimitRingsTitle => 'Les limites d’aujourd’hui';

  @override
  String get insightsDailyBudgetLabel => 'Budget journalier';

  @override
  String get insightsNoDailyLimit => 'Pas de limite journalière';

  @override
  String insightsBonusIncluded(String minutes) {
    return '+$minutes bonus';
  }

  @override
  String insightsRingUsedOfLimit(String used, String limit) {
    return '$used de $limit';
  }

  @override
  String insightsRingOverLimit(String minutes) {
    return 'Par $minutes';
  }

  @override
  String insightsRingLeft(String minutes) {
    return 'Il reste $minutes';
  }

  @override
  String get insightsCategoriesTitle => 'Temps par catégorie';

  @override
  String get insightsAllCategories => 'Tous';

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
  String get insightsSortTime => 'Par heure';

  @override
  String get insightsSortCategory => 'Par catégorie';

  @override
  String get insightsTrendTitle => 'Tendance quotidienne';

  @override
  String get insightsTrendLimitLine => 'Limite journalière';

  @override
  String insightsTrendPeakAndAvg(String peak, String avg) {
    return '$peak  ⁇  $avg moyen par jour';
  }

  @override
  String get insightsTimelineTitle => 'Calendrier des activités';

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
  String get insightsTimelineSms => 'Message texte';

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
  String get verifyEmailTitle => 'Confirmez votre email';

  @override
  String verifyEmailBody(String email) {
    return 'Nous avons envoyé un lien vers $email. Ouvrez-le pour terminer la configuration de OSRA. Vous pouvez l’ouvrir sur n’importe quel appareil.';
  }

  @override
  String get verifyEmailCheckButton => 'Je l’ai confirmé.';

  @override
  String get verifyEmailNotYet =>
      'Pas encore confirmé. Ouvrez d’abord le lien dans l’e-mail, puis réessayez.';

  @override
  String get verifyEmailCheckFailed =>
      'Impossible de vérifier votre e-mail de confirmation. Réessayez.';

  @override
  String get verifyEmailResend => 'Envoyer un nouveau lien';

  @override
  String get verifyEmailResent =>
      'Si l’e-mail n’est pas arrivé, un nouveau lien est en route. Vérifiez aussi votre dossier spam.';

  @override
  String get verifyEmailResendFailed =>
      'Impossible d’envoyer ça. Vérifiez votre connexion et réessayez.';

  @override
  String get phoneSectionTitle => 'Codes de message texte';

  @override
  String get phoneSectionBody =>
      'Obtenez un code de connexion à 6 chiffres par message texte. Si vous avez également configuré une application d’authentification, OSRA demande son code à la place.';

  @override
  String get phoneStatusNone => 'Aucun numéro de téléphone ajouté';

  @override
  String phoneStatusVerified(String masked) {
    return 'Numéro se terminant par $masked';
  }

  @override
  String get smsStatusOn => 'Les codes de message texte sont activés';

  @override
  String get smsStatusOff => 'Les codes de message texte sont désactivés';

  @override
  String get phoneAddButton => 'Ajouter un numéro de téléphone';

  @override
  String get phoneChangeButton => 'Changer le numéro de téléphone';

  @override
  String get smsTurnOnButton => 'Activer les codes de message texte';

  @override
  String get smsTurnOffButton => 'Désactiver les codes de message texte';

  @override
  String get smsSignOutNote =>
      'Activer ou désactiver des codes, ou changer votre numéro, vous déconnecte sur tous les appareils, y compris celui-ci.';

  @override
  String get phoneStatusLoadFailed =>
      'Impossible de charger les paramètres de votre téléphone.';

  @override
  String get phoneVerifyTitle => 'Vérifiez votre numéro de téléphone';

  @override
  String get phoneChangeTitle => 'Modifier votre numéro de téléphone';

  @override
  String phoneNumberHelper(String example) {
    return 'Incluez le code pays, par exemple $example.';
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
    return 'Le nombre se terminant par $masked est vérifié.';
  }

  @override
  String get smsLoginTitle => 'Entrez le code de votre message texte';

  @override
  String smsLoginBody(String masked) {
    return 'Nous avons envoyé un code à 6 chiffres au téléphone se terminant par $masked. Il expire dans 5 minutes.';
  }

  @override
  String get smsLoginVerify => 'Vérifiez et connectez-vous';

  @override
  String get smsLoginCantGetCode =>
      'Vous ne pouvez pas obtenir le code? Utilisez un code de récupération';

  @override
  String get smsLoginStartOver => 'Recommencer';

  @override
  String get securitySignedOutNotice =>
      'Vos paramètres de connexion ont changé, vous avez donc été déconnecté sur chaque appareil.';

  @override
  String phoneErrInvalidNumber(String example) {
    return 'Saisissez le numéro complet avec l’indicatif du pays, par exemple $example.';
  }

  @override
  String get phoneErrCountry =>
      'Les codes de message texte ne sont pas encore disponibles pour les numéros dans ce pays.';

  @override
  String get phoneErrAuthenticatorNeeded =>
      'Entrez le code actuel de votre application d’authentification pour confirmer que c’est vous.';

  @override
  String get phoneErrCooldown =>
      'On vient d’envoyer un code. Attendez une minute avant de demander un autre.';

  @override
  String get phoneErrDailyLimit =>
      'Vous avez demandé trop de codes aujourd’hui. Réessayez demain, ou utilisez un code de récupération.';

  @override
  String get phoneErrSmsUnavailable =>
      'Nous ne pouvons pas envoyer de messages texte pour le moment. Réessayez dans quelques minutes.';

  @override
  String get phoneErrSmsDisabled =>
      'Les codes de message texte sont désactivés pour le moment.';

  @override
  String get phoneErrDeliveryFailed =>
      'Nous n’avons pas pu envoyer de texte à ce numéro. Vérifiez-le et réessayez.';

  @override
  String get phoneErrWrongCode =>
      'Ce code n’est pas correct. Vérifiez le message texte et réessayez.';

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
  String get chatNameUncertainTitle => 'Le nom du chat n’est pas certain';

  @override
  String get chatNameUncertainBody =>
      'Nous ne pouvions pas savoir avec certitude de quel chat ce message venait. Si le message vous inquiète, parlez avec votre enfant et regardez son téléphone ensemble.';

  @override
  String get chatNameUncertainButton => 'Compris';

  @override
  String deleteChildButton(String child) {
    return 'Supprimer $child de OSRA';
  }

  @override
  String deleteChildTitle(String child) {
    return 'Supprimer $child?';
  }

  @override
  String deleteChildBody(String child) {
    return 'Cela supprime définitivement les règles, les alertes, l’historique d’activité et de localisation de $child, et désapparie leurs téléphones. Ces téléphones ne seront plus protégés.';
  }

  @override
  String get deleteChildConfirm => 'Supprimer définitivement';

  @override
  String get deleteChildWrongProof =>
      'Ce mot de passe ou code n’est pas correct. Rien n’a été supprimé.';

  @override
  String get deleteChildRateLimited =>
      'Trop de tentatives. Attendez quelques minutes et réessayez. Rien n’a été enlevé.';

  @override
  String deleteChildFailed(String child) {
    return 'Nous n’avons pas pu confirmer si $child a été supprimé. Vérifiez votre liste de famille avant d’essayer à nouveau.';
  }

  @override
  String deleteChildDone(String child) {
    return '$child a été retiré. Leurs téléphones ne sont plus protégés.';
  }

  @override
  String get alertCategoryChildDeleted => 'Enfant enlevé';

  @override
  String alertTitleChildDeleted(String child) {
    return '$child a été supprimé';
  }

  @override
  String alertBodyChildDeleted(String who, String child) {
    return '$who a supprimé $child de votre famille sur OSRA. Les données de $child ont été supprimées et leurs téléphones ne sont plus protégés. Si c’était une erreur, $who peut ajouter $child à nouveau et coupler leurs téléphones.';
  }

  @override
  String get alertTitleLocationDisabled => 'Localisation désactivée';

  @override
  String get alertBodyLocationDisabled =>
      'Les services de localisation ont été désactivés sur cet appareil. D’autres applications sont bloquées jusqu’à ce que la localisation soit réactivée.';

  @override
  String get alertTitleLocationRestored => 'Localisation retournée sur';

  @override
  String get alertBodyLocationRestored =>
      'L’emplacement est de retour pour cet appareil. L’utilisation normale a repris.';

  @override
  String commandRefusedLocationServicesDisabled(String command, String device) {
    return '$command n’a pas pu s’exécuter car l’emplacement est désactivé sur $device. Activez l’emplacement dans les paramètres du téléphone et réessayez.';
  }

  @override
  String get homeAddPhoneTitle => 'Ajoutez votre numéro de téléphone';

  @override
  String get homeAddPhoneBody =>
      'Ajoutez un numéro de téléphone vérifié afin que votre enfant puisse vous joindre lorsqu’il appuie sur Appeler un parent.';

  @override
  String get alertMarkReviewed => 'Marquer comme révisé';

  @override
  String get alertMarkAllReviewed => 'Marquer tout comme révisé';

  @override
  String get alertReviewed => 'Révisé';

  @override
  String durationMinutes(int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: '$minutes minutes',
      one: '1 minute',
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
    return 'Limite journalière: $duration';
  }

  @override
  String weekendLimitDuration(String duration) {
    return 'Limite week-end: $duration';
  }

  @override
  String screenTimeTodayBadge(String day, String limitName, String duration) {
    return 'Aujourd’hui ($day): $limitName limite, $duration';
  }

  @override
  String screenTimeDaysRange(String firstDay, String lastDay) {
    return '$firstDay–$lastDay';
  }

  @override
  String screenTimeNotTodayNote(String days, String otherLimit) {
    return 'Cette limite s’applique à $days. Aujourd’hui utilise la limite $otherLimit.';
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
  String get searchAlertSearchedLabel => 'Recherches';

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
      'Les mots de recherche ne sont plus disponibles dans le coffre-fort.';

  @override
  String scheduleOverlapSchool(String days) {
    return 'Cela chevauche les heures d’école sur $days. Changez l’un d’eux.';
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
      'Toujours allumé, pour la sécurité de votre enfant';

  @override
  String notifyLevelsOffConfirmTitle(String category) {
    return 'Désactiver les notifications pour $category ?';
  }

  @override
  String get notifyLevelsOffConfirmBody =>
      'Vous ne recevrez pas de notification pour ces alertes. Elles apparaîtront toujours dans Alertes.';

  @override
  String get notifyLevelsOffConfirm => 'Éteignez';

  @override
  String get notifyLevelsLoadFailed =>
      'Impossible de charger les paramètres de notification. Vérifiez votre connexion et réessayez.';

  @override
  String get notifyLevelsSummaryDefault => 'Tous sur';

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
      'Les notifications push sont désactivées pour toute la famille dans les préférences Digest. Seules les alertes SOS et de protection atteignent ce téléphone jusqu’à ce qu’elles soient réactivées.';

  @override
  String get notifyLevelsNoAlertAccess =>
      'Votre rôle dans cette famille n’inclut pas les alertes, de sorte que ce téléphone ne reçoit aucune notification d’alerte. Le propriétaire de la famille peut changer cela.';
}
