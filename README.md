# KodiGo

KodiGo turns a lesson PDF into an English–Tagalog study pack for Android, iOS and web. After preparation, summaries, original paragraph citations, adaptive questions, flashcards and progress use data saved on the device or in the browser.

## Run the app

From the project directory, run `flutter pub get` and `flutter run -d <device-id>`. Find available IDs with `flutter devices`. The Water Cycle example and pack import work without configuring a generator.

Android debug APK — `flutter build apk --debug`. The iOS app targets iOS 14 and later. On a Mac with Xcode, run `open -a Simulator`, then `flutter devices` and `flutter run -d <simulator-id>`. To build the iOS simulator app separately, run `flutter build ios --simulator`.

## Run the web app

From the project directory, build the web app and start the existing Python server:

```sh
flutter build web --no-web-resources-cdn
python -m pip install -r backend/requirements.txt
python backend/server.py
```

Open [KodiGo](http://127.0.0.1:8080/) in your browser. The server hosts `build/web` and handles `/extract` and `/generate` on the same origin. Set `OPENROUTER_API_KEY` in the server environment to generate new packs. The Water Cycle example and pack import work without an API key.

For Chrome development with hot reload, run the backend separately and use `flutter run -d chrome --dart-define=KODIGO_GENERATOR_URL=http://127.0.0.1:8080/generate`. That same build option lets a separately hosted web app use an existing HTTPS generator URL.

## Deploy to Vercel

Run `python deploy/prepare_vercel.py` from the project directory with Flutter on PATH. It builds KodiGo and prints a deployment directory under `build` containing the web assets, Vercel configuration and the existing Python API.

From the printed directory, run `vercel link` to select the KodiGo project, then run `vercel deploy --prod`. Add `OPENROUTER_API_KEY` to the project's Production environment variables before deploying to enable live generation.

The Vercel site uses same-origin `/extract` and `/generate` endpoints and accepts PDFs up to 4 MiB to fit Vercel's function payload limit. The local server continues to accept PDFs up to 12 MiB.

## Prepare new PDFs

Install the backend dependencies with `python -m pip install -r backend/requirements.txt`. Create an [OpenRouter API key](https://openrouter.ai/settings/keys), then set `OPENROUTER_API_KEY` in the backend environment and run `python backend/server.py`. The backend uses [Nemotron 3 Ultra (free)](https://openrouter.ai/nvidia/nemotron-3-ultra-550b-a55b:free) and validates each generated pack before returning it. Use public or synthetic lesson material when testing because NVIDIA asks users to keep personal and confidential data out of the free endpoint.

Firebase Hosting serves the web app. For PDF generation on Firebase, deploy the Python backend to an HTTPS service and pass `--dart-define=KODIGO_GENERATOR_URL=https://your-backend.example/generate` when building the web app. Keep the OpenRouter key in the backend environment.

For the Android emulator, run:

```powershell
flutter run -d emulator-5554 --dart-define=KODIGO_GENERATOR_URL=http://10.0.2.2:8080/generate
```

For iOS and physical devices, give the app an HTTPS generator URL reachable from the device. The bundled server is for local development. Put remote access behind an authenticated, rate-limited HTTPS gateway before making it available to students. Keep the provider key in the backend environment.

Preparing a lesson validates the PDF locally, extracts and normalizes selectable paragraphs via `POST /extract` (with CORS enabled for Chrome preview, and `GET /health` for readiness), lets the student verify the lesson title and extracted paragraphs, and sends the confirmed text to `POST /generate` (raw `application/pdf` uploads to `/generate` remain supported). It accepts text-based PDFs up to 12 MB, 40 pages and 35,000 characters. Use a PDF with selectable text for scanned material.

## Study and transfer

Catch-up starts at Level 1 and Practice starts at Level 2. Three consecutive first-try correct answers raise the level. Two consecutive exhausted questions lower it. Each completed question contributes one mastery result to its tagged skill. The student can reopen the app at the current question and hint stage.

Share exports a versioned KodiGo JSON pack through the device share sheet or a browser download. Use **Open a pack file** on the receiving device to import it. The file carries the study material and exact stored excerpts. Session history and mastery stay in the originating app or browser profile.

## Verify

Run `python -m pytest -v backend/tests`, `flutter analyze`, and `flutter test`. Use this student walkthrough for platform testing and the proposal's evaluation:

1. Prepare a new study pack from a short teacher-provided PDF with selectable text. Check a summary citation and a question-feedback citation against the PDF.
2. Start Catch-up. Trigger the two hints, leave the app mid-question, enable airplane mode and reopen it. Verify the question and hint survive. Finish the session and check each skill's progress.
3. Start Practice and confirm the Level 2 starting point. Switch the interface to Tagalog, then review the English and Filipino sides of a card. Use **Show again** and verify the card returns.
4. Share a pack file and import it on a clean installation. Check summary, citations and cards offline. Then try an invalid pack and verify existing lessons remain available.
5. Ask each of the 20 participants to rate the interface, core features including offline saving and bilingual support, and overall usability. The proposal targets at least 16 favorable ratings.

## Reference behavior

The five Water Cycle questions follow the verified sample paths. The sample header uses eight as the display maximum, while the session ends when its five questions are used. Generated lessons use their own question count. The mockup supplies the wordmark, type, color palette, layout and reference flow. Native file picking, speech and sharing use the device's system interfaces.
