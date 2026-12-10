// Alle deutschen Texte des Startbildschirms. en.js hat dieselben Schlüssel; {name} ist ein Platzhalter.
export default Object.freeze({
  'nowPlaying.none': 'Es läuft nichts',
  'nowPlaying.untitled': 'Wiedergabe',

  'status.connected': 'Home Control',
  'status.connecting': 'Verbinde mit Home Control …',
  'status.unreachable': 'Home Control nicht erreichbar',
  'status.storeFailed': 'Kopplungen nicht lesbar',
  'status.unpaired': 'Nicht gekoppelt',

  'hero.ok': 'OK',

  'row.apps': 'Apps',
  'tile.settings': 'Einstellungen',

  'opens.website': 'Öffnet die Website von {name}',
  'opens.app': 'Öffnet {name}. Dort die eigene Fernbedienung des Macs verwenden.',
  'opens.jellyfin': 'Öffnet Jellyfin',
  'opens.settings': 'Öffnet die Einstellungen',
  'opens.other': 'Öffnet {name}',

  'pair.title': 'Mit Home Control koppeln',
  'pair.body': 'Öffne in Home Control das Setup und füge diesen Mac über seine Adresse hinzu.',
  'pair.address': 'Dieser Mac: {address}',
  'pair.hint': 'So wird gekoppelt',

  'unreachable.title': 'Home Control ist nicht erreichbar',
  'unreachable.body': 'Die Apps funktionieren weiterhin.',
  'storeFailed.title': 'Die Kopplungen dieses Macs sind nicht lesbar',
  'storeFailed.body': 'Home Control kann sich wieder verbinden, sobald Mac Media Center neu startet. Starte es in den Einstellungen neu.',

  'settings.title': 'Einstellungen',
  'settings.homeControl': 'Home Control',
  'settings.status.connected': 'Verbunden',
  'settings.status.connecting': 'Verbinde …',
  'settings.status.unreachable': 'Nicht erreichbar',
  'settings.status.storeFailed': 'Kopplungen nicht lesbar',
  'settings.status.unpaired': 'Nicht gekoppelt',
  'settings.address': 'Adresse dieses Macs: {address}',
  'settings.unpair': 'Home Control entkoppeln',
  'settings.restart': 'Mac Media Center neu starten',
  'settings.pairHelp': 'So wird gekoppelt',
  'settings.language': 'Sprache',
  'settings.display': 'Bild und Energie',
  'settings.idleOff': 'Bildschirm bei Inaktivität ausschalten',
  'settings.idleOffNote': 'Ein laufendes Video zählt nie als Inaktivität.',
  'settings.idle.0': 'Nie',
  'settings.idle.15': '15 Min.',
  'settings.idle.30': '30 Min.',
  'settings.idle.60': '1 Stunde',
  'settings.idle.120': '2 Stunden',
  'settings.about': 'Info',
  'settings.version': 'Mac Media Center {version}',
  'settings.protocol': 'Protokollversion {version}',
  'settings.fingerprint': 'Zertifikat',

  // Jede Sprache in ihrer eigenen Sprache, in jeder Datei gleich.
  'language.en': 'English',
  'language.de': 'Deutsch',

  'unpair.title': 'Home Control entkoppeln?',
  'unpair.body': 'Home Control steuert diesen Mac nicht mehr, bis du ihn im Setup von Home Control wieder koppelst.',
  'unpair.cancel': 'Abbrechen',
  'unpair.confirm': 'Entkoppeln',

  'keyboard.field': 'Text',
  'keyboard.space': 'Leerzeichen',
  'keyboard.enter': 'Eingabe',
  'keyboard.done': 'Fertig',
  'keyboard.symbols': '?123',
  'keyboard.letters': 'ABC',

  'prompt.title': 'Home Control erlauben?',
  'prompt.body': 'Home Control unter {host} möchte diesen Mac steuern.',
  'prompt.name': 'Es nennt diesen Mac „{name}“.',
  'prompt.countdown': 'Schließt in {seconds} s',
  'prompt.allow': 'Erlauben',
  'prompt.deny': 'Nicht erlauben',

  'toast.paired': 'Home Control ist gekoppelt',
  'toast.pairingFailed': 'Koppeln fehlgeschlagen. Versuche es im Setup von Home Control erneut.',
  'toast.storeFailed': 'Die Kopplungen dieses Macs sind nicht lesbar. Starte Mac Media Center in den Einstellungen neu.',

  'volume.level': 'Lautstärke',
  'volume.muted': 'Stumm',
  'volume.fixed': 'Die Lautstärke regelt der Fernseher',

  'pairHelp.title': 'Mit Home Control koppeln',
  'pairHelp.step1': 'Öffne Home Control auf deinem Handy oder Computer.',
  'pairHelp.step2': 'Öffne das Setup und füge diesen Mac über seine Adresse hinzu.',
  'pairHelp.step3': 'Adresse dieses Macs: {address}',
  'pairHelp.step3Unknown': 'Verwende die Adresse dieses Macs in deinem Heimnetz.',
  'pairHelp.step4': 'Wenn dieser Fernseher „Home Control erlauben?“ fragt, drücke OK.',

  'panel.back': 'Zurück',
});
