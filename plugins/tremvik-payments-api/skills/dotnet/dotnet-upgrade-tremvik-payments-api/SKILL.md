---
name: "dotnet-upgrade-tremvik-payments-api"
description: "Upgrade or migrate existing C# code to a version of the Tremvik Payments API .NET SDK. Two cases: a TremvikPaymentsSDK package version bump (upgrade, update, bump, a new major version, breaking changes), and replacing hand-written HTTP calls to Tremvik Payments API with the SDK, with or without a move to a new API version. Load it before editing any file for the move, in place of dotnet-integrate-tremvik-payments-api: it finds the changes that still compile. .NET/C# only; never load it for another language."
---

# Tremvik Payments API .NET SDK — Upgrading to a new SDK version, or moving existing code onto the SDK

Do the steps in order. Do not use `dotnet-integrate-tremvik-payments-api`, `tremvik-payments-api-planner` or `tremvik-payments-api-plan.md` for this work. They plan new code from the SDK map. This work starts from code that already runs, and its risk is what changes under that code with no build error.

## Never

- Never change the package version, or add the package, before the table of step 3 is written (the file `step1-table.md`). After that edit, the build errors take over and you stop looking for the changes that still compile.
- Never cut a file short with `head`, `tail`, `Select-Object -First`, `Select-String` or any filter. Read it in parts instead. A filter shows the lines you thought to look for, and the change that breaks this code is one you did not think of.
- Never run a script's steps yourself or write your own diff. Run the script. It follows members and operations to SDK files your code never names; a diff made by hand stops at the names.
- Never decide from memory which SDK types, routes or fields your code uses. The script decides. What you remember of this SDK is some other version of it.
- Never conclude that a script cannot run for your case. Step 0 has a line for every starting point, and each line has fallbacks. Code with no older SDK version is not an error: it is entry B.
- Never write a member of an SDK type you have not opened at the new version. A type with a similar name does not have the same members.
- Never skip a file because it is short. A one-line attribute change breaks code.
- Never take silence in a doc as a fact about the code. If the source shows a cursor, a limit or a flag, the source wins.

## 0. Before you start, and your starting point

### Before you start

Do both before you read or change anything else. Step 8 needs them, and neither can be had once the code is edited.

1. **The commit you begin from.** In each project that is a git checkout, run `git -C <project> rev-parse HEAD` and `git -C <project> status --short`. The commit is `<start>` in step 8. Changes the status shows are not yours: name them in the summary and leave them as they are.
2. **The baseline.** Build the untouched code and run its tests (`dotnet build`, `dotnet test`). Write down each failure. A test that fails now was not broken by your change, and after the first edit you can no longer tell the two apart. If the code cannot be built or tested here, write down the error it gave.

### Find your starting point

Look at how the code you move calls Tremvik Payments API today: search its `.csproj`, `.props` and `Directory.Packages.props` files for package references, and its source for the calls.

| Today the code calls the API through | Entry | Start at |
| --- | --- | --- |
| `TremvikPaymentsSDK`, at an older version | A | step 1A |
| its own HTTP code with no SDK package for this API | B | step 1B |

- If the code is of more than one kind, run the step 1 of each, with the same `<out>`.
- Code that calls the API through another package (an SDK for this API that is not `TremvikPaymentsSDK`) is not covered by this skill yet. Do not adapt step 1A or 1B to it. Say so to the person who asked, and do not edit until they decide.
- Steps 2 to 8 are the same for every entry. Where an entry differs, the step says so.

These names are used in every line below. Use full paths everywhere.

- `<skill-dir>`: the folder that holds this SKILL.md.
- `<new-tag>`: the SDK version you move to. If the person named none, use `3.1.1`, the version the companion skills of this plugin describe, and say so. For another version this skill and its scripts work the same, but a companion skill can name a member that version does not have: the file you opened at `<new-tag>` wins, and you report the difference. To list the versions: `git ls-remote --tags https://github.com/mehnoorsiddiqui/tremvik-payments-dotnet-sdk`.
- `<project>`: the folder of the code you move. Add one more `--project` for each other folder of code that calls the API.
- `<test-project>`: the folder of its tests. Step 1A takes it as one more `--project`. Step 1B takes it as `--test-project`, so that what only the tests name is listed apart from what your code does.
- `<out>`: a new folder in the system temp directory, outside the project. Use the same `<out>` for every script line of this task, every time you run one.

**The SDK source.** The scripts get it. Do not clone, download or unpack the SDK yourself, also where another skill tells you to clone it: use this source in place of that clone.

- Entry A: the repository the diff script's summary names. Read a file of it with the `git -C <repository> show <new>:<file>` line the summary prints. `sdk-map.md` is at its top.
- Entry B: the folder `<out>/sdk-new`. It holds the whole SDK at the new version as files, with `sdk-map.md` at its top.

## 1A. From an older version of this SDK: run the diff script

Run this one line. Replace only the `<...>` parts.

```
git -c "alias.sdk-upgrade-diff=! bash '<skill-dir>/scripts/sdk-upgrade-diff.sh'" sdk-upgrade-diff --sdk https://github.com/mehnoorsiddiqui/tremvik-payments-dotnet-sdk --package TremvikPaymentsSDK --new <new-tag> --project <project> --project <test-project> --out <out>
```

Rules for this line, and for every other script line of this skill:

- Copy it as written. It works from PowerShell, cmd, bash and zsh.
- Do not replace it with plain `bash` (on Windows that can start WSL).
- Keep the space after `!`. Without it, an interactive bash or zsh reads `!bash` as a history expansion.
- If the script stops with an error, fix the one thing the error names (a tag, a path, the git version) and run the same line again.

Fallbacks for this line, in this order:

1. If the script cannot find the old version in the `.csproj` or `.props` files, replace `--package TremvikPaymentsSDK` with `--old <old-tag>`.
2. If the clone fails, or the repository is gone, replace `--sdk https://github.com/mehnoorsiddiqui/tremvik-payments-dotnet-sdk` with `--sdk nuget:TremvikPaymentsSDK`. The script then gets each version's NuGet package and uses the source commit the package names. If there is none, it decompiles the package (this needs `ilspycmd`).
3. If you were given the SDK source as folders or archives (`.zip`, `.tar.gz`, `.nupkg`), drop `--sdk` and `--package` and pass `--old <old-source-path> --new <new-source-path>`. If there is one folder with an entry per version, pass it as `--sdk <folder>` and keep `--new <new-tag>`.

If the project references no version of `TremvikPaymentsSDK` at all, you are not in entry A. Go back to step 0.

## 1B. From your own HTTP code: run the wire-map script, then settle the API version

### 1B-1. Run the wire-map script

Your code names no SDK type yet, so the diff script finds nothing in it. This script finds the SDK's operations and records by what your code puts on the wire: its routes, its JSON field names and its string values.

```
git -c "alias.sdk-wire-map=! bash '<skill-dir>/scripts/sdk-wire-map.sh'" sdk-wire-map --sdk https://github.com/mehnoorsiddiqui/tremvik-payments-dotnet-sdk --new <new-tag> --project <project> --test-project <test-project> --out <out>
```

- The rules of step 1A's line apply to this line.
- If the clone fails and you were given the SDK source at the new version as a folder, pass `--sdk <folder>` and drop `--new`.

**The old side is your own code.** "Old" in the table of step 3 is what your code does today: the type of its own field, the list of values it knows, the default it sends. The script names the place in your code for each one (`yours:`).

### 1B-2. Find the API version your code calls today, and the one the SDK calls

Moving onto the SDK can also move your code to another version of the API, and the two moves need different checks.

- **Yours.** The version segment of the base URL your code uses (`/v2`), or a version header it sends. Look where the URL is stored: a constant, settings, a config file, an environment variable, a database row.
- **The SDK's.** *Servers & auth* in `<out>/sdk-new/sdk-map.md` gives the base URL at `<new-tag>`, with its version segment.

Write both as the first lines of the table of step 3. If nothing you can read says which version your code calls, treat the two as different and say so.

### 1B-3. The same API version, or a new one

**The same.** The move changes how your code calls the API, not what the API does. Write "same API version" under *How I compared the versions* and go to step 2. What can now come back differently is then only what the SDK's types are stricter about than your code was: a member the SDK marks required, an enum value your code never handled.

**Different.** The API also changes under your code: fields are renamed, operations are removed, values are added or left out. Do not look for what happened between the two versions: do not run the step 1A line, and do not compare SDK versions. Your code can come from any API version, and there may be no SDK for it. What counts is what your code does today and what the SDK does at `<new-tag>`. Compare those two directly:

- the wire map's files put your code beside the SDK at `<new-tag>`. A renamed field shows there as "NO member", or as a member of some other record;
- `wire-docs.txt` says how each operation behaves at `<new-tag>`: what it leaves out, what to call instead, which header or limit it needs.

## 2. Read everything the script wrote

Each script prints a summary that lists its files under "Read". Read each file to its last line, in parts if it is long.

### The diff script's files (entry A)

1. `used-diff.txt` — code changes in the SDK files your code uses.
2. `removed-used.txt` — things your code uses that the new version removes.
3. `limits-used.txt` — validation limits that changed.
4. `doc-diff.txt` — doc comments that changed. This is where the SDK says what a change means and what replaced a removed member.
5. `enum-values.txt` — enum values added or dropped.

Then do these checks:

- **A1. `used-files.txt`.** If your code uses an SDK file that is missing (for example through a helper), add its path on its own line, with a `# reason` line above it. Never delete a line. Run the same script line again with the same `<out>`: it keeps your lines and rebuilds every other file.
- **A2.** If `used-diff.txt` shows a member whose type file is not in `used-files.txt`, do A1 for it.
- **A3. `removed-used.txt`.** If an entry says a type was renamed or moved, run the compare command it gives.
- **A4. `limits-other.txt`.** For each file: if your code builds that record (also inside another request), do A1 for it. If not, write "not built" for it in the table in step 3.
- **A5. `not-compared.txt`.** It lists what changed in the SDK's runtime (`Core/`) and in its build files, which the diff leaves out. If it lists a file, read that file's change with the `git diff` line the summary prints. A runtime change gives no build error: a retry default, a timeout, the type an error is thrown as. Each one your code relies on is a row of the table. For a build file, check that the package still supports your project's target framework before step 3's package edit.
- **A6. The base URL.** The SDK's client, options, auth and `Servers/` files are in `used-files.txt` whenever they changed, named in your code or not. If `used-diff.txt` shows a new version segment in the default base URL, find every place your code or its settings set a base URL (a constant, settings, a config file, an environment variable, a database row). A stored URL with the old segment sends the new version's requests to the old API version. It is a row of the table.
- **A7.** Open `no-code-change.txt`, `added.txt` and `removed.txt`. You use `added.txt` and `removed.txt` again in step 7.

To see a declaration with its doc comment at either version, run the `git -C <repository> show` line the summary prints, with the version and the file you want. The summary names the repository and the two versions the script compared. Doc comments explain defaults, filters, paging and what a removed member was for. Never filter them out.

### The wire-map script's files (entry B)

1. `wire-decisions.txt` — what the move makes you decide. Read it first. It has four parts: each call of your code that has no operation at the new version, shown as your code writes it, with the operations whose doc comment names it and their inputs; each operation whose error answer can carry the result of the call; each SDK enum your code branches on in a `switch`, with the new values that have no branch; each field that is gone from the records and that your code still reads. Each entry is a row of the table, and `wire-table-rows.md` has those rows started. This file does not stand in for the six below: they hold everything that is not a decision.
2. `wire-routes.txt` — each API route your code calls, one block per method and route with every place that has it, and the SDK operation with that route and method. "NO operation" means the SDK at the new version has no operation on that route. It does not yet mean the API dropped it: check B1 settles that. The block lists every operation to search. Routes that only the test project names come last, as test expectations to update.
3. `wire-records.txt` — each SDK record those operations send or return that your code reaches, member by member, with your own declaration beside it. The marks (`=`, `+`, `!`, `.`) are explained at the top of the file. A `!` line is a required member your code has no field for.
4. `wire-moved.txt` — each field name your code uses that is on none of those records: where the SDK has it now, or that no member has it any more. For one that is gone it also gives the operations whose route ends in that name, and every line of your code that reads it, views (`.cshtml`, `.razor`) included.
5. `wire-enums.txt` — each enum those operations reach, when your code has one of its values as a string: the values your code has, and the values it does NOT have.
6. `wire-optional.txt` — each member your code uses that the SDK does NOT mark required. On a record you receive, the API may leave it out, and your code then gets null with no error and no build break. Part 1 lists the ones your code compares with a value (with `==`, `!=`, `Equals`, `is` or a `switch`, or an enum value it has as a string); part 2 lists the rest.
7. `wire-docs.txt` — what the SDK's doc comments say about each operation your code calls, each record it sends or returns, each member your code uses, and each input and required member of a record you send. The other files show names and types. This one says what they mean, and a change that still compiles is often written only here.

Then do these checks:

- **B1. Routes.** Three things can be wrong with the routes the script found. Settle all three, and run the same line again after you write a file.
  - *A route is missing.* Compare the summary's route count with the calls your code makes. A route built from joined strings or constants is not found whole. Write each missing one in `<out>/wire-routes-in.txt` as `<METHOD> <route>`.
  - *A route is wrong.* A route marked `~~` is a string your code joins with others. If it is one piece of a longer route, the operations listed under it are not the ones your code calls, and they put records in `wire-records.txt` that your code never touches. Write the whole route in `wire-routes-in.txt`, and the piece in `<out>/wire-routes-ignore.txt`, as the file prints it. Do the same for a string that is not a call of this API at all.
  - *A route has "NO operation".* Your call works today, so find out which of these it is and write it in the table:
    1. The API version stays the same (step 1B-3): the API still serves the route and the SDK does not cover it. Keep your HTTP call as it is, and list it under *HTTP calls I kept, and why*.
    2. The API version changes, and another operation at `<new-tag>` gives the result your code relies on: replace the call in step 7. Look in `wire-decisions.txt`, part 1, first: it shows the call as your code writes it, the operations whose doc comment names it, and their inputs. Then `wire-docs.txt`, where the SDK often says that an operation is gone and what takes its place. Then read the doc comments of the operations `wire-routes.txt` lists under the route.
    3. The API version changes, and no operation at `<new-tag>` gives that result: the SDK cannot tell you whether the new API version still serves the route. Keep the call on the base URL it uses today, list it under *HTTP calls I kept, and why*, and say that nothing checked it against the new API version. Do not make a working call fail on a guess.
- **B2. Field names.** The script reads `[JsonProperty("...")]`, `[JsonPropertyName("...")]` and `[DataMember(Name = "...")]`. `wire-dynamic.txt` lists the lines of your code that build or read JSON another way (`JObject`, `JsonNode`, `JsonElement`, an anonymous object); a string template is not listed, so look for those yourself. Write each field name those lines send or read in `<out>/wire-names.txt` and run the same line again. The lines stay listed: you are done when each of their field names is in `wire-names.txt`.
- **B3. `used-files.txt`.** Do A1, with the wire-map line.
- **B4. `wire-enums.txt`.** A value your code does not have is either new, or one your code never handled. Either can come back now. For an enum your code reads, each such value is a row of the table. For a listed enum your code never reads (it shares a word such as `pending` with one your code does read), write one row: "not read by this code".
- **B5. `wire-optional.txt`.** For each member in part 1, open every operation that returns its record and read the operation's doc comment under `<out>/sdk-new`. It may say that this operation leaves the member out (a list that returns summaries, a field set only in some states) and how to get the value another way: another operation, a filter, a read of one item. When the member can be missing where your code reads it, a fallback in your code (`??`, the first item, a default) silently picks something else. Each member in part 1 is a row of the table. For part 2, check what your code does when the member is null, and add a row for each one where null changes what your code does.
- **B6. `wire-docs.txt`.** Read the text of each operation, then of its records and members, beside the code of yours that makes the call or reads the answer. Add a row for each sentence that says something your code does not do today: a value this call leaves out and where to get it, another call to make first or afterwards, a header or a limit, how the list is paged, a result that is not final yet. In "What can now come back", write what your code would do if you left it as it is. Do not write "same as before" for it unless you traced it (step 6).
- **B7. `wire-decisions.txt`.** Each entry is a row of the table. Copy its row from `wire-table-rows.md` and finish it in step 3.
  - *Part 1, a call with no operation.* One row for each value the call sends today: an amount, an id, a key, a header. Check B1 says which of its three cases the route is.
  - *Part 2, an error answer that can carry the result.* Read what the operation's doc comment says about that status. Write what your code does with that status today, and what it has to return now (step 5).
  - *Part 3, a new enum value with no branch.* One row per value. The script wrote one for each: do not merge them.
  - *Part 4, a field that is gone.* Open every line the entry lists, the views too. A view is not compiled with your code: it breaks, or shows nothing, after everything else is green.

  The script finds a `switch`. It does not find an `if` chain: for an enum your code compares another way, check B4 still gives the rows.

To see a declaration with its doc comment, open the file under `<out>/sdk-new`.

## 3. Write the table, then change the package version

### Write the table

Write the table before any edit, as the file `<out>/step1-table.md`. "The table" and "the table of step 3" in this skill are that one file. Its first lines are the entry (A or B), each script line you ran and, for entry B, the two API versions of step 1B-2.

Under those lines, put the heading `Needs a person's decision` and list each row where the new version leaves your code no correct answer to give by itself: a value it can no longer send, a result it can no longer return, a doc comment and SDK code that disagree. Write "none" if there is none. It is the first thing the person who asked reads.

Then add one row for:

- every SDK member your code sets or reads,
- every value your code builds itself (keys, ids, references, joined strings),
- every enum value that is new to your code: **one row per value**. A row that counts them ("16 new codes") does not count.

Entry A: add one row for each of these too:

- the base URL and its version segment, where your code or its settings set one (check A6);
- each change of `not-compared.txt` that your code relies on (check A5).

Entry B: add one row for each of these too, whether or not a script file names it. Your code did each of them by hand, and the SDK now does it or needs it set:

- credentials, and how a token is obtained and renewed;
- how the class that holds the SDK client is registered: it must live as long as the app, or the SDK's tokens are lost on every request (`dotnet-client-initialization`, *A class of your own that holds the SDK client*);
- the base URL and its version segment, also where a URL is stored (settings, config, a database row);
- what your code reads from an error response, for each status it handles, and for each status in part 2 of `wire-decisions.txt` whether your code handles it today or not;
- retries, timeout and cancellation, also the ones a handler or a policy around your HTTP client adds (a `DelegatingHandler`, Polly): kept beside the SDK's own retries, they multiply the attempts;
- the idempotency key of each write;
- how each list is paged;
- how the package's assemblies reach the folder your code is loaded from;
- each route with "NO operation", with what check B1 found, and one row for each value that call sends today;
- each entry of `wire-decisions.txt` (check B7). Start from its row in `wire-table-rows.md`.

Use these columns:

```
| Member | Old: type, attributes, default | New: type, attributes, default | Longest value the code builds | What can now come back that could not before | Action | Source: script file and heading, or SDK file |
| --- | --- | --- | --- | --- | --- | --- |
```

- Entry A: fill each row from `used-diff.txt`, `removed-used.txt`, `limits-used.txt` and `enum-values.txt`.
- Entry B: fill "New" from `wire-records.txt`, `wire-moved.txt`, `wire-enums.txt`, `wire-optional.txt` and `wire-docs.txt`, and "Old" from your own code at the place the script names.
- "What can now come back" means: missing, null, an empty list, or a new enum value. Write "none" if nothing.
- "Action" is what you do about the row, in a few words: nothing, and why the result is still right; send it, change it or leave it out; return it; replace it, and with what; keep the HTTP call. For a new enum value write `own branch`, or `default:` and why the default result is right for that value. The check of step 8 reads those words.
- "Source" names the script file and the heading the row came from (`wire-enums.txt "OrderStatus"`, `wire-docs.txt "Orders.CancelOrder"`), or the SDK file you opened. Do not cite a line number: the files change each time the script runs. A row with no source is a guess.
- When a doc comment and the SDK's code disagree (the comment describes a value the enum does not have, a default the code does not set), write both in the row and follow the code. List the row under `Needs a person's decision`: only a call to the API settles it.
- Every cell must be filled. A table in your head does not count.

### Then change the package version, and nothing else

Only now change the package version (entry A), or add the package reference at `<new-tag>` (entry B). Change nothing else in that edit, then build.

The build errors are the changes the compiler found for you. The rows of the table with no build error are the ones nothing else will find.

Entry B: after the build, check that the SDK's assembly is in the folder your code is loaded from. A project that a host application loads as a plugin often does not copy its packages' assemblies to its output: look at `CopyLocalLockFileAssemblies` in the project file and in the sibling projects.

## 4. Load the companion skill for each kind of change

| The new version changes | Load |
| --- | --- |
| anything: load it always | `dotnet-getting-started` — the SDK's identity, its namespaces, which writes take a real idempotency key, sensitive data. Skip its *SDK source* clone: the scripts already got the source |
| models, enums, types of fields or properties, how values are represented or accessed | `dotnet-models` |
| operations or request records | `dotnet-calling-endpoints` |
| environments, retries, timeouts or logging | `dotnet-configuration-resilience` |
| client setup | `dotnet-client-initialization` |
| credentials | `dotnet-authentication` |
| errors | `dotnet-error-handling` |
| a test you add or change | `dotnet-testing` |

Entry B: every kind is new to your code. Load every row but the last, and the last when you add or change a test.

The companion skills were written for new integrations, so they speak of things this task does not have. Read them this way:

- A "contract sheet" or a row of `tremvik-payments-api-plan.md`: the table of step 3. There is no plan file in this task, and you do not write one.
- A "map row" or "map page": the operation's page under `map/operations/` in the SDK source the scripts got, at `<new-tag>`.
- Where a companion skill and this skill disagree about how to get or read the SDK source, this skill wins for this task. The script lines and the `git` lines this skill gives are not the scanning those skills forbid.

## 5. Rewrite each use the new version's way

- Write each use of a changed member the way its companion skill says, as in a fresh integration.
- These are defects: a string comparison on a typed member, a cast, a serializer, a `[JsonConverter]`, reflection, or any use of `src/TremvikPaymentsApi/Core/` to make the code compile.
- Change only what the new version forces.
- Keep the signature of every method, record and type in your own code that other code calls. Convert between your types and the SDK's types where you call the SDK. Entry B: this is the layer you keep. A method of the layer you replace that only wrapped an operation the new version removed is the exception: step 7, *Promise*.
- If the new SDK makes an old signature impossible, search for every caller (tests included) before you change it.

Entry B — say which layer you replace:

- The layer you replace is the one that talks to the API: the code that builds URLs, headers and JSON and reads status codes.
- The layer you keep is what the rest of your code calls: your services and their signatures.
- For each class of your own that only carries JSON for the API (a wire model), decide: use the SDK's model in its place, or keep it because code outside the replaced layer uses it. Write the decision for each class under *Declarations or tests I removed, and why*. Keeping a copy of an SDK model only to avoid editing its callers is a decision too: report it.
- These are defects: a raw HTTP call left beside the SDK for a route the SDK has an operation for, a second JSON serializer for the same API. A call that check B1 told you to keep is not a defect: it is reported.

Behaviour you keep, and gaps you do not:

- "Keep the behaviour" means keep the results your code gives. It does not mean keep what the old code lacked.
- If the old code made one attempt per call, that is a gap, not a behaviour. Keep the SDK's default retries. To hold one write at one attempt, turn retries off on that call (`dotnet-configuration-resilience`, *Making a write safe under retries*, option 3). Do not turn retries off on the client for it: that also stops every read from being retried.
- If an error answer carries the result the call was meant to create, return that result. That the old code threw on that status is a gap, not a behaviour. A new key for each call does not rule the case out: when the SDK sends a request again, it reuses the key, so the second attempt can get this answer. Entry B: `wire-decisions.txt`, part 2, lists these answers.
- If you remove something the SDK does by default, name what you removed and what it costs in the summary.

## 6. Check what you send and what comes back

### What you send

For each row of the table where your code builds a value:

- Compare the longest value the code can build with the new limit.
- Check that every member that became required gets a value. Entry B: every `+` and `!` line of `wire-records.txt` on a record you send.
- Check that every value fits the member's new type.

The SDK never checks validation attributes. The provider refuses the request at runtime.

If a value can break a rule, decide what the code does and report that decision.

### What comes back

For each row where something new can now come back, do all five:

1. **Example.** Write one response that has the new value: the member missing, the new enum value, the empty list.
2. **Trace.** Follow it through every place your code reads that member, to the final result (a total, a balance, a status, an allow or refuse, the message a person sees).
3. **Judge the result.** Is the final result still correct? Not "does it still run". Watch `==`, `Equals`, dictionary lookups, `switch` and `Where`. A missing value matches nothing, so the record silently drops out of a sum, count or check. A new enum value falls into `default` or `_ =>`: that is handled only if the row says, for that value, why the default result is right for it. If the result is still correct, change nothing and say so.
4. **Fix the meaning.** Read the member's doc comment to learn what the API means by the new value. A record with a missing member still exists and still counts. Do not:
   - leave a comparison because it compiles,
   - filter out records without the value,
   - substitute `""`, a default or a placeholder,
   - throw where the old code returned an answer.

   Throw only if no correct answer exists, and report it.
5. **Test.** If the project has tests, add one that feeds in the example and checks the final result. If no test covers the code you changed, say so in the summary, and do not write that the change is tested.

Example (invented names, to show the method):

```
Row:      LineItem.CategoryId   was: string   now: string? (can be missing)
Example:  a line item with no CategoryId
Trace:    GetFoodTotal -> items.Where(i => i.CategoryId == foodId).Sum(i => i.Price)
Result:   the item is skipped, so the total is too low. No error. WRONG.
Bad fix:  i.CategoryId ?? ""            (still skipped)
Bad fix:  .Where(i => i.CategoryId != null)   (still skipped)
Good fix: read the doc comment for when CategoryId is left out; get the
          category another way so the item is still counted
Test:     feed in the item with no CategoryId; assert the total includes it
```

A second example, for a new enum value:

```
Row:      Charge.DeclineReason   was: 5 values   now: 6 values (new: needs-customer-action)
Example:  a declined charge with DeclineReason needs-customer-action
Trace:    Describe(reason) -> switch ... _ => "The card was declined."
Result:   the customer is told the card was declined. They had to confirm
          the payment with their bank and could have. WRONG.
Good fix: read the doc comment of the new value; give it its own branch
          and its own message
Test:     feed in the new value; assert the message tells them what to do
```

## 7. Replace what the new version removed

For each entry in `removed-used.txt`, each "NO operation" in `wire-routes.txt` that check B1 says to replace, each "NO member" in `wire-moved.txt`, and anything else your code uses that is gone:

1. **Purpose.** Write what your code used it for, as the result the caller relies on. Not the SDK member's name.
2. **Search.** Look for what gives that result in the new version, in this order (entry B has no diff files: read `wire-docs.txt` in place of `doc-diff.txt`, and skip `removed-used.txt`, `used-diff.txt`, `added.txt` and `removed.txt`):
   - `doc-diff.txt`, which you read in step 2: go back to the comments the new version added on the type, on the operation and on the operations beside it. That is where the SDK says a member was renamed, where a value moved to, or which operations take the place of a removed one;
   - the entry in `removed-used.txt`: the old doc comment or `[Obsolete]` message often names the replacement, and it lists members the same file adds. A member listed there with the same type and the same doc comment as the removed one is a rename;
   - members the new version adds to models your code still uses (`used-diff.txt`, or the `!` and `.` lines of `wire-records.txt`);
   - every operation of the controller that lost it, and of controllers that work on the same records, including new ones in `added.txt` and the ones `wire-routes.txt` lists under the route. Read their doc comments. Check `removed.txt` for what went with it.

   Keep the command you searched with.
3. **Replace.** If you find it, keep the promise and rebuild the request:
   - **Promise.** The promise is the result you wrote in point 1. The method the rest of your code calls still delivers it: that method, its signature and its callers stay, and so do its tests. Change a test only where it asserts the old request. Entry B: that method is in the layer you keep (step 5). A method of the layer you replace that only wrapped the removed operation can go; move its work into the method that called it.
   - **Request.** Build the request from the new operation's doc comments and the doc comments of its request members. For each value the old call sent, and each member of the new request, decide: send it, change it, or leave it out. A value your method receives is an input to that decision; it is not a reason to send it. Entry B: each of those decisions is a row of the table, written before the edit (check B7).
   - **Readers.** A removed member or field is replaced only when every place that read it still gets its data: each line `wire-moved.txt` lists for it, the views (`.cshtml`, `.razor`) included. Fixing the one place that fed a total or a status is not enough when a page still shows the list.
   - **Cases.** List the states the record can be in when your method runs, including changes made outside your code (in the provider's dashboard, or by another system). Check that the request is right in each state.
   - **Test.** If the project has tests, add one for each case where the new request differs from the old one. Assert what is sent and the result your method returns.

   If several candidates fit, compare them. Prefer the one that gives the result in the same call and leaves the records in the same end state as before. A candidate that needs later calls to finish, or leaves pending what the old code completed, changes the method's behaviour. Report which you picked and why. Use a new member only to replace something removed.
4. **Nothing found.** Keep the method. Make it fail the same way your code already reports a provider failure. Report the lost behaviour and the search that found nothing. For a removed model member with no replacement, delete the code that sets it, and change a test only where it asserts that member.

These are defects:

- a method of your own that is deleted, unless it is in the layer you replace (Entry B, step 5) and its work moved to its caller,
- a method left with an empty body,
- a method that returns success without calling the API.

The extension-data bag does not bring back a removed member.

## 8. Finish

Build, and run the tests of every project (`dotnet build`, `dotnet test`). Compare the result with the baseline of step 0: a test that passed there and fails now is yours to fix. If a new test assertion fails, find out why before you change the assertion.

Entry B: check that every decision of `wire-decisions.txt` was taken. Pass each `--project` of step 1B, not the test project:

```
git -c "alias.wire-check=! bash '<skill-dir>/scripts/wire-check.sh'" wire-check --out <out> --project <project>
```

It lists each decision with no finished row in the table, and each new enum value whose row says `own branch` while your code names the value nowhere. Finish the row, or the code, and run the line again until it prints `0 open`. Do not write the summary before that, and do not edit `wire-pending.tsv`.

Print every declaration and test your change removed. `<start>` is the commit of step 0:

```
git -c "alias.removed-declarations=! bash '<skill-dir>/scripts/removed-declarations.sh'" removed-declarations --start <start> --project <project> --project <test-project>
```

For each line, find what replaced it. If nothing did, or the signature changed, either restore it or name the SDK change that made it impossible. Entry B: a declaration of the layer you replaced (step 5) needs no replacement; say which layer it was in. If the script says a project is not a git checkout, list by hand what you removed from it.

Write the summary with these headings. Keep the headings also when other instructions limit the length of the summary: shorten what is under them. Claim a check only if you can name the command that ran it.

```
## How I compared the versions
## Changes that still compile, and what I did about each
## Values that can now come back differently (example, result before, result after)
## Replacements for removed members (what replaced it, where I found it, why I picked it)
## HTTP calls I kept, and why
## Declarations or tests I removed, and why
## Behaviour the new version cannot keep
```

Under *How I compared the versions*, write the entry (A or B), each script line you ran, the files you read with the line counts the summary printed, and the build and test result of step 0 beside the one of this step. Entry B: write the two API versions of step 1B-2 too, and the last line the check script printed. If a script did not run, write the error it printed. "It could not run" with no error is not an answer.

Under *HTTP calls I kept, and why*, write "none" when every call goes through the SDK.
