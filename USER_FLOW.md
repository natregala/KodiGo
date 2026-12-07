# KodiGo user flow diagrams

Six connected flows based on KodiGo `main` at `9aab1a8`. Rounded nodes mark starts and destinations. Diamonds show decisions. A repeated screen name marks the same destination where a long return arrow would cross other paths.

[Combined PDF](output/pdf/KodiGo-User-Flow-Diagrams-v3.pdf) · [Individual PNGs](output/user-flow-diagrams-v3)

## 1. Mobile app structure and integration

```mermaid
flowchart TD
    launch([Launch KodiGo]) --> load["Load Water Cycle and read local storage"]
    load --> active{"Active session saved?"}
    active -->|Yes| resume([Resume the saved summary, question, or card])
    active -->|No| home["Open saved tab, or Lessons on first launch"]
    home --> tabs{"Which tab?"}
    tabs -->|Lessons| library["Lessons library"]
    tabs -->|Study| study["Study for selected pack"]
    tabs -->|Progress| progress["Progress for selected pack"]
    library -->|Tap a saved pack| study
    library -->|Choose a PDF| pdf([Device picker · Diagram 02])
    library -->|Share or open a pack file| transfer([Pack transfer · Diagram 06])
    study -->|Catch-up or Practice| quiz["Summary and quiz"]
    study -->|Flashcards| cards["Flashcard session"]
    progress -->|Study again| studyAgain([Study])
    progress -->|Flashcards| cards
    quiz -->|Finish quiz| done([Progress])
    quiz -->|Close or system Back| paths([Study])
    cards -->|Close, Back, or Back to Progress| cardDone([Progress])
    class active,tabs decision
    class launch,resume,pdf,transfer,studyAgain,done,paths,cardDone terminal
```

The bottom tabs are available outside a session. An active session can resume after leaving the app. Closing it explicitly ends the run. KodiGo uses the system file picker, share sheet, and speech engine. The app contacts the PDF service when preparing a new PDF.

Sources: `lib/main.dart`, `lib/screens.dart`, `lib/storage.dart`.

## 2. PDF import and text extraction

```mermaid
flowchart TD
    library([Lessons]) -->|Choose a file from your phone| picker["Open device PDF picker"]
    picker --> picked{"PDF selected?"}
    picked -->|No| back([Return to app])
    picked -->|Yes| valid{"File passes local checks?"}
    valid -->|No| fileError["Show file error"]
    valid -->|Yes| configured{"Service URL configured?"}
    configured -->|No| setup["Show setup message"]
    configured -->|Yes| extract["Upload PDF to /extract and show progress"]
    extract -->|Cancel| back
    extract -->|Response| outcome{"Extraction result?"}
    outcome -->|Success| preview["Check extracted text"]
    outcome -->|404 or 405| legacy([Generate directly from PDF · Diagram 03])
    outcome -->|Unreadable or request failed| error["Show extraction error"]
    preview -->|Review paragraphs and edit title| titleReady{"Title entered?"}
    titleReady -->|Yes · Create study pack| create([Generate from extracted text · Diagram 03])
    titleReady -->|No| disabled["Create study pack stays disabled"]
    preview -->|Choose another PDF| pickAgain([Reopen device picker])
    preview -->|Close| back
    fileError --> retry{"Next action?"}
    setup --> retry
    error --> retry
    retry -->|Choose another PDF| pickAgain
    retry -->|Dismiss| back
    class picked,valid,configured,outcome,titleReady,retry decision
    class library,back,legacy,create,pickAgain terminal
    class fileError,setup,error,disabled warning
```

The app checks that the file is nonempty, has a PDF signature, and is at most 12 MB. The service reads selectable text, removes repeated headers and footers where detected, and returns normalized paragraphs and any warnings. Limits are 40 pages and 35,000 characters. Image-only scans need a selectable text layer.

Sources: `lib/pdf_import.dart`, `lib/pdf_preview_sheet.dart`, `lib/screens.dart`, `backend/pdf_extractor.py`.

## 3. Study-pack generation and PDF references

```mermaid
flowchart TD
    confirm([Tap Create study pack]) --> send["Send confirmed title and paragraphs to /generate"]
    legacy([Older service without /extract]) --> raw["Send the PDF directly to /generate"]
    raw --> extract["Extract paragraphs on the server"]
    send --> model["Generate bilingual summaries, questions, hints, and cards"]
    extract --> model
    model --> pack["Return pack with numbered source paragraphs"]
    pack --> valid{"Valid pack returned?"}
    model -->|Request canceled| back([Return to app])
    model -->|Service fails| error["Show error and offer another PDF"]
    valid -->|No · invalid payload or reference| error
    valid -->|Yes| save["Save pack locally and open Study"]
    save --> paths{"Where is the citation?"}
    paths -->|Lesson summary| summary["Tap a numbered paragraph citation"]
    paths -->|Hint or final feedback| feedback["Tap See in lesson"]
    summary --> source["Open the stored lesson paragraph"]
    feedback --> source
    source -->|Close or dismiss| returnTo([Return to the same summary or feedback])
    class valid,paths decision
    class confirm,legacy,back,returnTo terminal
    class error warning
```

The model works from numbered lesson paragraphs. KodiGo checks that citations point to paragraphs inside the pack. Opening a citation reads the stored excerpt and works offline. Pack ID conflicts use the choices in diagram 06.

Sources: `lib/pdf_import.dart`, `lib/screens.dart`, `lib/study.dart`, `backend/server.py`.

## 4. Adaptive questions, hints, and feedback

```mermaid
flowchart TD
    study([Open Study]) --> path{"Which study path?"}
    path -->|Catch-up| basic["Level 1 summary"]
    path -->|Practice| practice["Level 2 summary"]
    basic -->|Start studying| question["Select an answer"]
    practice -->|Start studying| question
    question --> correct{"Correct?"}
    correct -->|Yes| feedback["Show correct feedback and explanation"]
    correct -->|No| wrong{"Wrong attempt number?"}
    wrong -->|First| hint1["Show Hint 1"]
    wrong -->|Second| hint2["Show Hint 2"]
    wrong -->|Third| reveal["Reveal correct answer and explanation"]
    hint1 -->|Try again| retry["Clear selection and retry the same question"]
    hint2 -->|Try again| retry
    retry --> question
    feedback -->|Continue| record["Record one result for the question’s skill"]
    reveal -->|Continue| record
    record --> remaining{"Unused questions left?"}
    remaining -->|No| complete([Save completed session and open Progress])
    remaining -->|Yes| streak{"Which streak was reached?"}
    streak -->|3 first-try correct| up["Raise level, up to Level 3"]
    streak -->|2 questions exhausted| down["Lower level, down to Level 1"]
    streak -->|Neither| level["Keep current level"]
    up --> next["Pick the next unused question"]
    down --> next
    level --> next
    next -->|Next question| question
    class path,correct,wrong,remaining,streak decision
    class study,complete terminal
    class hint1,hint2,reveal warning
```

KodiGo chooses a question at the current level or the nearest available level. Water Cycle Catch-up follows the sample order. Hints and final feedback link to the original paragraph. Close or system Back returns to Study and ends the run, while already recorded mastery stays saved.

Sources: `lib/screens.dart`, `lib/study.dart`, `lib/storage.dart`.

## 5. English/Tagalog support, flashcards, and read aloud

```mermaid
flowchart TD
    start([Use KodiGo]) --> action{"Which action?"}
    action -->|Switch language| language{"English or Tagalog?"}
    language -->|English| english["Show English interface and study text"]
    language -->|Tagalog| tagalog["Show Tagalog interface and study text"]
    english --> save([Save preference and stay on screen])
    tagalog --> save
    action -->|Flashcards from Study or Progress| direction{"Which card direction?"}
    direction -->|English to Tagalog| en["English term first"]
    direction -->|Tagalog to English| tl["Tagalog term first"]
    en --> card["View current card"]
    tl --> card
    card -->|Tap to flip| flipped["Show the other term and its definition"]
    flipped -->|Flip back| card
    card -->|Rate either side| rate{"How did you do?"}
    rate -->|Show again| queue["Move this card to the back"]
    rate -->|Got it| remove["Remove this card"]
    queue --> next([Show the next card])
    remove --> left{"Any cards left?"}
    left -->|Yes| next
    left -->|No| done["Cards done"]
    done -->|Back to Progress| progress([Progress])
    action -->|Read aloud on summary or question| speech["Use the selected study language"]
    card -->|Read aloud on either side| cardSpeech["Use the visible card side’s language"]
    speech --> voice{"Can device speech play?"}
    cardSpeech --> voice
    voice -->|Yes| play["Play audio"]
    voice -->|No| message["Show text-to-speech settings message"]
    play -->|Stop reading or audio ends| stay([Stay on the same screen])
    message --> stay
    class action,language,direction,rate,left,voice decision
    class start,save,next,progress,stay terminal
    class message warning
```

The language switcher is on Lessons and in the session header. Flashcard direction is independent of the interface language. On cards, audio reads the visible term and also reads the definition when flipped. KodiGo prefers a matching offline voice and otherwise asks the device speech engine for the language. Closing flashcards returns to Progress.

Sources: `lib/screens.dart`, `lib/study.dart`.

## 6. Offline storage, progress, and pack sharing/import

```mermaid
flowchart TD
    start([Saved pack or Lessons library]) --> action{"What do you want to do?"}
    action -->|Study offline| study["Open a saved or built-in pack"]
    study --> state["Save the active session, language, and mastery on device"]
    state -->|Reopen while active| resume([Resume the saved session])
    action -->|View results| progress["Progress for the selected pack"]
    progress --> results["See skill mastery, focus suggestion, and recent sessions"]
    results -->|Reset progress| reset{"Confirm reset?"}
    reset -->|Yes| cleared([Clear progress and keep the pack])
    reset -->|Cancel| backProgress([Return to Progress])
    action -->|Share| share["Export a versioned .kodigo.json file"]
    share -->|Choose a destination| send["Send or save using the system share sheet"]
    share -->|Dismiss| shareDone([Return to Lessons])
    share -->|Share fails| shareError([Show sharing error in Lessons])
    send --> recipient["Recipient receives a study-pack file"]
    action -->|Open a pack file| pick
    recipient --> pick["Pick the file on the receiving device"]
    pick -->|Picker dismissed| backLibrary([Return to Lessons])
    pick -->|File selected| valid{"Valid KodiGo pack?"}
    valid -->|No| invalid([Show unsupported-file or size error])
    valid -->|Yes| conflict{"Same ID, different content?"}
    conflict -->|No| store["Save or reopen the pack"]
    conflict -->|Yes| choice{"How to resolve it?"}
    choice -->|Replace| replace["Replace content and keep existing progress"]
    choice -->|Keep both| duplicate["Save a separate copy with a new ID"]
    choice -->|Cancel| backConflict([Return to Lessons])
    store --> open([Open Study for the pack])
    replace --> open
    duplicate --> open
    action -->|Delete a non-sample pack| deletePack{"Confirm delete?"}
    deletePack -->|Yes| deleted([Remove pack, progress, and history])
    deletePack -->|Cancel| backDelete([Return to Lessons])
    class action,reset,valid,conflict,choice,deletePack decision
    class start,resume,cleared,backProgress,shareDone,backLibrary,backConflict,backDelete,open,deleted terminal
    class shareError,invalid warning
```

A shared file carries study content and lesson excerpts. Mastery and completed session history stay on the original device. Progress shows up to five recent sessions. Importing the built-in Water Cycle pack opens the bundled copy. Deleting the selected pack switches the selection to Water Cycle.

Sources: `lib/screens.dart`, `lib/storage.dart`, `lib/study.dart`.
