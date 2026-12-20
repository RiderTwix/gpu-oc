# gpu-oc

`gpu-oc` liest und setzt unter Linux die Takt-Offsets von NVIDIA-Grafikkarten in MHz.
Der optionale systemd-Dienst übernimmt die gespeicherten Werte beim Systemstart.

## Hilfe aufrufen

Mit `gpu-oc help core` siehst du, wie du den GPU-Offset in MHz angibst.
Ersetze `core` durch den gewünschten Befehl oder lass ihn für die Übersicht weg.

```bash
gpu-oc help core
gpu-oc help apply
gpu-oc help config
gpu-oc help
```

Auch `gpu-oc core --help` und `gpu-oc core -h` zeigen die Hilfe zu `core`.
Für die Übersicht funktionieren ebenso `gpu-oc --help` und `gpu-oc -h`.
Die Hilfe benötigt weder `sudo` noch Zugriff auf die Grafikkarte.

## Im Alltag

| Befehl | Wirkung |
| --- | --- |
| `gpu-oc list` | Karten mit Index, Modell und UUID auflisten |
| `gpu-oc status` | Momentanen Takt und eingestellten Offset getrennt anzeigen |
| `gpu-oc limits` | Vom Treiber erlaubte Bereiche für Core und VRAM anzeigen |
| `sudo gpu-oc core 0` / `sudo gpu-oc memory 0` | Nur Core bzw. VRAM auf 0 MHz zurücksetzen |
| `sudo gpu-oc apply --core 0 --memory 0` | Beide Offsets gemeinsam setzen, hier auf 0 MHz |
| `gpu-oc config show` | Gespeicherte Konfiguration anzeigen |
| `gpu-oc config validate` | Datei, GPU-Zuordnung und Wertebereiche prüfen |
| `sudo gpu-oc config apply` | Gespeicherte Werte sofort anwenden |
| `sudo gpu-oc reset` | Beide Offsets der ausgewählten GPU auf 0 MHz setzen |

Bei `status`, `limits`, `core`, `memory`, `apply` und `reset` ist GPU 0 vorausgewählt.
Mit `gpu-oc --gpu 1 status` fragst du die zweite Karte ab. Anstelle der Zahl kannst du
die vollständige UUID aus `gpu-oc list` einsetzen. Die Auswahl steht vor dem Befehl.
Bei `help`, `list` und `config` ist `--gpu` unzulässig.

**Temporär oder dauerhaft?** `core`, `memory`, `apply` und `reset` lassen `/etc/gpu-oc.conf`
unverändert. Beim nächsten Start des Dienstes gelten wieder die gespeicherten Werte.
Das Rücklesen bestätigt die Offsets. Die Stabilität unter Last musst du separat testen.

## Dateien und Verzeichnisse

Der Starter `/usr/local/bin/gpu-oc` führt `gpu_oc.py` mit `/usr/bin/python3 -E -s` aus.
Python ignoriert dabei `PYTHON*`-Umgebungsvariablen und bindet das persönliche
Paketverzeichnis nicht automatisch ein. Die sieben Module liegen in `/usr/local/lib/gpu-oc/`.

| Modul | Aufgabe |
| --- | --- |
| `gpu_oc.py` | Kommandozeile, GPU-Auswahl und Ausgabe |
| `nvml.py` | Offsets für P0 über NVML lesen, setzen, prüfen und bei Fehlern die Wiederherstellung versuchen |
| `gpu_config.py` | Konfiguration nach GPU-UUID erzeugen, prüfen und anwenden |
| `gpu_lock.py` | Parallele Schreibzugriffe von gpu-oc auf dieselbe GPU über Sperrdateien in `/run/gpu-oc/` verhindern |
| `validation.py` | GPU-Index, UUID und Offset-Eingaben prüfen |
| `log_config.py` | Logdateien schreiben und bei 5 MiB rotieren, bis zu fünf Sicherungen |
| `wait_for_gpu.py` | Beim Dienststart auf eine erkennbare NVIDIA-GPU warten |

Änderungen im Git-Arbeitsverzeichnis werden erst nach dem Kopieren der Module systemweit wirksam.

## Systemstart und Konfiguration

`/etc/systemd/system/gpu-oc.service` startet als Root, wenn `/etc/gpu-oc.conf` existiert.
`wait_for_gpu.py` wartet bis zu 30 Sekunden auf mindestens eine Karte. Anschließend führt
systemd einmal `gpu-oc config apply` aus. **`active (exited)` ist der erwartete Zustand.**
Mit `Type=oneshot` und `RemainAfterExit=yes` bleibt der Dienst nach erfolgreichem Abschluss
als aktiv markiert. Es läuft kein dauerhafter Hintergrundprozess.

Um die Startwerte zu ändern, die Datei bearbeiten, prüfen und den Dienst neu starten.

```bash
sudoedit /etc/gpu-oc.conf
gpu-oc config validate && sudo systemctl restart gpu-oc.service
gpu-oc status
```

Bei mehreren GPUs prüft gpu-oc vor dem Schreiben alle Einträge. Ein Rücksetzversuch
betrifft nur die gerade bearbeitete Karte. Bereits abgeschlossene Karten behalten ihre Werte.

### Status und Protokolle

```bash
systemctl is-enabled gpu-oc.service
systemctl status gpu-oc.service --no-pager
sudo journalctl -b -u gpu-oc.service --no-pager
sudo tail -n 20 /var/lib/gpu-oc/gpu-oc.log
```

Aufrufe ohne Root-Rechte protokolliert gpu-oc standardmäßig in
`~/.local/state/gpu-oc/gpu-oc.log`, bei absolutem `XDG_STATE_HOME` unter
`$XDG_STATE_HOME/gpu-oc/gpu-oc.log`.

Mit `sudo systemctl disable --now gpu-oc.service` schaltest du den Autostart ab.
Die Offsets bleiben dabei erhalten. Mit `sudo gpu-oc --gpu 0 reset` setzt du beide Offsets von Karte 0 zurück.
Bei mehreren Karten den Befehl für jeden gewünschten Index wiederholen.

<details>
<summary><strong>Manuelle Erstinstallation unter Linux Mint</strong></summary>

Vorausgesetzt werden Python 3, systemd und ein NVIDIA-Treiber mit `libnvidia-ml.so.1`.
Für Offsets müssen Karte und Treiber `nvmlDeviceGetClockOffsets` und zum Schreiben
`nvmlDeviceSetClockOffsets` unterstützen. Getestet mit Python 3.12 und einer GeForce RTX 4090 D.

**Nur für eine Neuinstallation.** Im vertrauenswürdigen Projektverzeichnis ausführen.
Bei einem Fehler abbrechen und die Ursache prüfen.

```bash
sudo install -d -o root -g root -m 0755 /usr/local/lib/gpu-oc
sudo install -o root -g root -m 0644 -t /usr/local/lib/gpu-oc \
    gpu_oc.py nvml.py gpu_config.py gpu_lock.py validation.py log_config.py wait_for_gpu.py

sudo install -D -o root -g root -m 0755 /dev/stdin /usr/local/bin/gpu-oc <<'SH'
#!/bin/sh
exec /usr/bin/python3 -E -s /usr/local/lib/gpu-oc/gpu_oc.py "$@"
SH

gpu-oc list
gpu-oc status
```

Für den optionalen Autostart mit `gpu-oc config generate` eine Vorlage anzeigen.
Die Ausgabe enthält die **aktuell eingestellten** Offsets. Die gewünschten UUID-Abschnitte
mit `sudoedit /etc/gpu-oc.conf` übernehmen. Für einen neutralen Start in jedem Abschnitt
`core_offset = 0` und `memory_offset = 0` eintragen. Nur erprobte Werte dauerhaft speichern.

```bash
sudo chown root:root /etc/gpu-oc.conf
sudo chmod 0644 /etc/gpu-oc.conf
sudo install -o root -g root -m 0644 gpu-oc.service /etc/systemd/system/gpu-oc.service
sudo systemctl daemon-reload
gpu-oc config validate && sudo systemctl enable --now gpu-oc.service
gpu-oc status
```

</details>

<!-- Captain's log: No Klingon opera was broadcast during startup. -->
