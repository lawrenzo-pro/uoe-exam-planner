# Exam Planner

A Flutter interface for the local exam timetable parser and calendar tools.
The app supports PDF, XLSX, and XLSM timetables, unit-filtered exam calendars,
and configurable study-plan calendars.

## Run locally

1. Install the Python dependencies from the project root:

   ```sh
   python -m pip install -r code/requirements.txt
   ```

2. Start the local processing API:

   ```sh
   cd code
   python exam_api.py
   ```

   The API binds to `127.0.0.1:8765` by default. Local parsing and calendar
   creation do not use Gemini.

3. In a separate terminal, launch the Flutter app:

   ```sh
   cd app
   flutter run -d chrome
   ```

The app can also be run on desktop or a mobile simulator. For a physical device,
the API address must point to a reachable computer, and the API must be
deliberately configured to listen on a trusted network interface. The API has
no authentication, so do not expose it to an untrusted network.

The app reviews timetable contents locally and asks before continuing when
warnings are present. Calendar files are saved through the platform's file
picker. The Python CLI agent remains available separately with
`python code/exam_agent.py`.

Gemini fallback is off by default. Enable the in-app switch to send extracted
timetable text and enrolled unit names to Gemini only when local parsing finds
no usable exam rows. Configure `GEMINI_API_KEY` in `code/.env` (or in the
process environment) to use that fallback; the key stays on the computer
running the local API and is never placed in the Flutter app.
