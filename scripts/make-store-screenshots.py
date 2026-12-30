#!/usr/bin/env python3
"""App Store screenshots: brand ground, caption in IBM Plex Sans Condensed, the app screen below.
Input: raw 1206x2622 simulator captures (synthetic data). Output: appstore/screenshots/*.png (English) and one folder per
other language, at 1320x2868 (iPhone 6.9"). Take the captures with -AppleLocale en_GB, so numbers read 1,200 m."""
import sys, os
from PIL import Image, ImageDraw, ImageFont
RAW = sys.argv[1] if len(sys.argv) > 1 else '.'
OUT = os.path.join(os.path.dirname(__file__), '..', 'appstore', 'screenshots')
FONTS = os.path.join(os.path.dirname(__file__), '..', 'app', 'HealthAccess', 'Resources', 'Fonts')
W, H = 1320, 2868
GROUND, INK, SUB = (13, 54, 107), (255, 255, 255), (205, 226, 251)
# file, raw capture, then per language: caption (two lines), line below it. Chinese has its own script and rules.
RAWS = [('01-export', '10-export.png'), ('02-import', '20-import.png'), ('03-plan', '22-parts.png'),
        ('04-workout', '14-workout.png'), ('05-prompts', '15-prompts.png'), ('06-privacy', '33-settings-end.png')]
TEXTS = {
    '': [
        ('Your Watch data, as files\nyour AI can read', 'Workouts, sleep and heart rate, in a folder you own.'),
        ('Workout plans from your AI,\nonto your Watch', 'Your AI writes it. One tap puts it on your Watch.'),
        ('Every step of the plan,\nready on your wrist', 'With its name, its goal and its heart rate zone.'),
        ('Every part of a workout,\nwith pace and heart rate', 'Your AI reads the details, not a screenshot.'),
        ('Good questions\nfor your AI', 'Eleven prompts, from check-ins to training weeks.'),
        ('No account. No server.\nYour folder.', 'Usage statistics are off, and never hold health data.'),
    ],
    'de-DE': [
        ('Watch-Daten als Dateien,\ndie deine KI lesen kann', 'Training, Schlaf und Puls in deinem Ordner.'),
        ('Trainingspläne von deiner KI\ndirekt auf die Watch', 'Deine KI schreibt den Plan. Ein Tipp, und er ist da.'),
        ('Jeder Abschnitt des Plans\nan deinem Handgelenk', 'Mit Name, Ziel und Pulszone.'),
        ('Jeder Teil des Trainings\nmit Tempo und Puls', 'Deine KI liest die Details, keinen Screenshot.'),
        ('Gute Fragen\nfür deine KI', 'Elf Ideen, vom Rückblick bis zur Trainingswoche.'),
        ('Kein Konto. Kein Server.\nDein Ordner.', 'Statistiken sind aus und nie mit Gesundheitsdaten.'),
    ],
    'es-ES': [
        ('Los datos de tu Watch,\nen archivos para tu IA', 'Entrenos, sueño y pulso, en una carpeta tuya.'),
        ('Planes de tu IA,\ndirectos a tu Watch', 'Tu IA escribe el plan. Un toque lo pone en tu Watch.'),
        ('Cada paso del plan,\nlisto en tu muñeca', 'Con su nombre, su objetivo y su zona de pulso.'),
        ('Cada parte del entreno,\ncon ritmo y pulso', 'Tu IA lee los detalles, no una captura de pantalla.'),
        ('Buenas preguntas\npara tu IA', 'Once ideas, del repaso semanal al plan nuevo.'),
        ('Sin cuenta. Sin servidor.\nTu carpeta.', 'Estadísticas desactivadas y sin datos de salud.'),
    ],
    'fr-FR': [
        ('Les données de ta Watch,\nen fichiers pour ton IA', 'Entraînements, sommeil et pouls, dans ton dossier.'),
        ("Les plans de ton IA,\ndirectement sur ta Watch", 'Ton IA écrit le plan. Un geste et il est sur ta Watch.'),
        ('Chaque étape du plan,\nprête à ton poignet', 'Avec son nom, son objectif et sa zone cardiaque.'),
        ("Chaque partie de la séance,\navec allure et pouls", "Ton IA lit les détails, pas une capture d'écran."),
        ('De bonnes questions\npour ton IA', 'Onze idées, du bilan de la semaine au plan suivant.'),
        ('Sans compte. Sans serveur.\nTon dossier.', 'Statistiques désactivées, sans données de santé.'),
    ],
    'it': [
        ('I dati del tuo Watch,\nin file per la tua IA', 'Allenamenti, sonno e battito, in una cartella tua.'),
        ('I piani della tua IA,\ndritti sul tuo Watch', 'La tua IA scrive il piano. Un tocco e arriva sul Watch.'),
        ('Ogni passo del piano,\npronto al polso', 'Con nome, obiettivo e zona cardiaca.'),
        ("Ogni parte dell'allenamento,\ncon passo e battito", 'La tua IA legge i dettagli, non uno screenshot.'),
        ('Buone domande\nper la tua IA', 'Undici idee, dal riepilogo al nuovo piano.'),
        ('Senza account. Senza server.\nLa tua cartella.', 'Le statistiche sono spente e mai con dati di salute.'),
    ],
}
bold = ImageFont.truetype(os.path.join(FONTS, 'IBMPlexSansCondensed-Bold.ttf'), 96)
semi = ImageFont.truetype(os.path.join(FONTS, 'IBMPlexSansCondensed-SemiBold.ttf'), 50)

def wrap(draw, text, font, width):
    if '\n' in text: return text.split('\n')
    words, lines, line = text.split(), [], ''
    for w in words:
        t = (line + ' ' + w).strip()
        if draw.textlength(t, font=font) <= width: line = t
        else: lines.append(line); line = w
    lines.append(line); return lines

for lang, texts in TEXTS.items():
    os.makedirs(os.path.join(OUT, lang), exist_ok=True)
    for (name, raw), (head, sub) in zip(RAWS, texts):
        img = Image.new('RGB', (W, H), GROUND); d = ImageDraw.Draw(img)
        y = 150
        for line in wrap(d, head, bold, W - 180):
            d.text((W / 2, y), line, font=bold, fill=INK, anchor='ma'); assert d.textlength(line, font=bold) <= W - 60, line; y += 110
        y += 30
        for line in wrap(d, sub, semi, W - 220):
            d.text((W / 2, y), line, font=semi, fill=SUB, anchor='ma'); y += 64
        shot = Image.open(os.path.join(RAW, raw)).convert('RGB')
        sw = 1000; sh = round(shot.height * sw / shot.width)
        shot = shot.resize((sw, sh), Image.LANCZOS)
        top = max(y + 70, H - sh - 60)
        mask = Image.new('L', (sw, sh), 0); ImageDraw.Draw(mask).rounded_rectangle((0, 0, sw - 1, sh - 1), radius=118, fill=255)
        frame = Image.new('RGB', (sw + 16, sh + 16), (40, 84, 140))
        fmask = Image.new('L', frame.size, 0); ImageDraw.Draw(fmask).rounded_rectangle((0, 0, sw + 15, sh + 15), radius=126, fill=255)
        x = (W - sw) // 2
        img.paste(frame, (x - 8, top - 8), fmask); img.paste(shot, (x, top), mask)
        img.save(os.path.join(OUT, lang, name + '.png'), optimize=True)
        print(lang or 'en', name, img.size, 'caption ends', y, 'screen top', top, 'screen bottom', top + sh)
