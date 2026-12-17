---
name: "dotnet-upgrade-tremvik-payments-api"
description: "Moving existing C# code onto a version of the Tremvik Payments API .NET SDK — a package version bump on code that already uses the SDK, code that calls Tremvik Payments API through its own HTTP client, or code that uses another SDK for Tremvik Payments API. Load it before editing any file for the move; it sets the workflow for each starting point, the companion skill to load for each kind of change, and how to find the changes that still compile. .NET/C# only; never load it for another language."
---

# Tremvik Payments API .NET SDK — Upgrading to a new SDK version, or moving existing code onto the SDK

Do the steps in order. Do not use `dotnet-integrate-tremvik-payments-api`, `tremvik-payments-api-planner` or `tremvik-payments-api-plan.md` for this work.

## Never

- Never change the package version, or add the package, before step 3 is done. After that edit, the build errors take over and you stop looking for the changes that still compile.
- Never cut a file short with `head`, `tail`, `Select-Object -First`, `Select-String` or any filter. Read it in parts instead.
- Never run a script's steps yourself or write your own diff. Run the script.
- Never decide from memory which SDK types, routes or fields your code uses. The script decides.
- Never conclude that a script cannot run for your case. Step 0 has a line for every starting point, and each line has fallbacks. Code with no older SDK version is not an error: it is entry B or C.
- Never write a member of an SDK type you have not opened at the new version. A type with a similar name does not have the same members.
- Never skip a file because it is short. A one-line attribute change breaks code.
- Never take silence in a doc as a fact about the code. If the source shows a cursor, a limit or a flag, the source wins.

## 0. Find your starting point

Look at how the code you move calls Tremvik Payments API today: search its `.csproj`, `.props` and `Directory.Packages.props` files for package references, and its source for the calls.

| Today the code calls the API through | Entry | Start at |
| --- | --- | --- |
| `TremvikPaymentsSDK`, at an older version | A | step 1A |
| its own HTTP code (`HttpClient`, RestSharp, Refit and the like), with no SDK package for this API | B | step 1B |
| another package for this API: any SDK that is not `TremvikPaymentsSDK` | C | step 1C |

- If the code is of more than one kind, run the step 1 of each, with the same `<out>`.
- Steps 2 to 8 are the same for every entry. Where an entry differs, the step says so.

These names are used in every line below. Use full paths everywhere.

- `<skill-dir>`: the folder that holds this SKILL.md.
- `<new-tag>`: the SDK version you move to.
- `<project>`: the folder of the code you move. Add one more `--project` for each other folder that calls the API, including the test project.
- `<out>`: a new folder in the system temp directory, outside the project. Use the same `<out>` for every script line of this task, every time you run one.

**The SDK source.** The scripts get it. Do not clone, download or unpack the SDK yourself, also where another skill tells you to clone it: use this source in place of that clone.

- Entry A: the repository the diff script's summary names. Read a file of it with the `git -C <repository> show <new>:<file>` line the summary prints. `sdk-map.md` is at its top.
- Entries B and C: the folder `<out>/sdk-new`. It holds the whole SDK at the new version as files, with `sdk-map.md` at its top.

## 1A. From an older version of this SDK: run the diff script

Run this one line. Replace only the `<...>` parts.

```
git -c "alias.sdk-upgrade-diff=! bash '<skill-dir>/scripts/sdk-upgrade-diff.sh'" sdk-upgrade-diff --sdk https://github.com/mehnoorsiddiqui/tremvik-payments-dotnet-sdk --package TremvikPaymentsSDK --new <new-tag> --project <project> --project <test-project> --out <out>
```

Rules for this line, and for the line of step 1B:

- Copy it as written. It works from PowerShell, cmd, bash and zsh.
- Do not replace it with plain `bash` (on Windows that can start WSL).
- Keep the space after `!`. Without it, an interactive bash or zsh reads `!bash` as a history expansion.
- If the script stops with an error, fix the one thing the error names (a tag, a path, the git version) and run the same line again.

Fallbacks for this line, in this order:

1. If the script cannot find the old version in the `.csproj` or `.props` files, replace `--package TremvikPaymentsSDK` with `--old <old-tag>`.
2. If the clone fails, or the repository is gone, replace `--sdk https://github.com/mehnoorsiddiqui/tremvik-payments-dotnet-sdk` with `--sdk nuget:TremvikPaymentsSDK`. The script then gets each version's NuGet package and uses the source commit the package names. If there is none, it decompiles the package (this needs `ilspycmd`).
3. If you were given the SDK source as folders or archives (`.zip`, `.tar.gz`, `.nupkg`), drop `--sdk` and `--package` and pass `--old <old-source-path> --new <new-source-path>`. If there is one folder with an entry per version, pass it as `--sdk <folder>` and keep `--new <new-tag>`.

If the project references no version of `TremvikPaymentsSDK` at all, you are not in entry A. Go back to step 0.

## 1B. From your own HTTP code: run the wire-map script

Your code names no SDK type yet, so the diff script finds nothing in it. This script finds the SDK's operations and records by what your code puts on the wire: its routes, its JSON field names and its string values.

```
git -c "alias.sdk-wire-map=! bash '<skill-dir>/scripts/sdk-wire-map.sh'" sdk-wire-map --sdk https://github.com/mehnoorsiddiqui/tremvik-payments-dotnet-sdk --new <new-tag> --project <project> --project <test-project> --out <out>
```

- The rules of step 1A's line apply to this line.
- If the clone fails and you were given the SDK source at the new version as a folder, pass `--sdk <folder>` and drop `--new`.

**The old side is your own code.** There is no older SDK to compare with. "Old" in the table of step 3 is what your code does today: the type of its own field, the list of values it knows, the default it sends. The script names the place in your code for each one (`yours:`).

**If the SDK has a version for the API version your code targets today**, compare with it too. List the tags: `git -C <out>/sdk-src tag --list`. If one matches, run the step 1A line with `--old <that-tag>` in place of `--package TremvikPaymentsSDK`, and the same `<out>`. It keeps the SDK files the wire map listed and writes the five diff files for them. If none matches, write "no SDK version for the old API version" under *How I compared the versions*. That is not a failure, and not a reason to stop or to skip a step.

## 1C. From another SDK: list its calls, then run the wire-map script

Never diff the other SDK against this one. Two generators write the same API in different shapes, so nearly every line differs and the changes you look for are lost among them. Compare what goes over the wire instead.

1. Find every call your code makes into the old SDK: search for its namespace and its client type. Write `<out>/old-sdk-calls.md` with one row per call:

   ```
   | Your method | Old SDK call | HTTP method and route | Field names it sends and reads | Values it compares or sends |
   | --- | --- | --- | --- | --- |
   ```

   Take the route and the field names from the old SDK's own source or package (the path on the operation, the JSON attribute on each member). Never from memory. Write field names and values as they are on the wire (`salesTaxAmount`, `card-payment`), not as the old SDK's C# names.
2. Copy those three columns into the files the script reads, one entry per line:
   - `<out>/wire-routes-in.txt`: `POST /payments/{id}/refunds`
   - `<out>/wire-names.txt`: `salesTaxAmount`
   - `<out>/wire-values.txt`: `card-payment`
3. Run the line of step 1B.
4. The old SDK has its own way of doing each of these. For each one your code uses, add a row to the table of step 3, with the old SDK's way under "Old" and this SDK's way under "New":
   - how an enum is compared, and what an unknown value looks like;
   - how a missing or null member looks;
   - what a call returns around the payload (status, headers, a response wrapper);
   - which exception types your code catches, and what it reads from each;
   - how a list is paged;
   - retries, timeout, base URL and credentials: where each is set;
   - how the client is constructed and registered.

## 2. Read everything the script wrote

Each script prints a summary that lists its files under "Read". Read each file to its last line, in parts if it is long.

### The diff script's files (entry A, and entry B or C when an old SDK version was compared)

1. `used-diff.txt` — code changes in the SDK files your code uses.
2. `removed-used.txt` — things your code uses that the new version removes.
3. `limits-used.txt` — validation limits that changed.
4. `doc-diff.txt` — doc comments that changed.
5. `enum-values.txt` — enum values added or dropped.

Then do these checks:

- **2a. `used-files.txt`.** If your code uses an SDK file that is missing (for example through a helper), add its path on its own line, with a `# reason` line above it. Never delete a line. Run the same script line again with the same `<out>`: it keeps your lines and rebuilds every other file.
- **2b.** If `used-diff.txt` shows a member whose type file is not in `used-files.txt`, do 2a for it.
- **2c. `removed-used.txt`.** If an entry says a type was renamed or moved, run the compare command it gives.
- **2d. `limits-other.txt`.** For each file: if your code builds that record (also inside another request), do 2a for it. If not, write "not built" for it in the table in step 3.
- **2e.** Open `no-code-change.txt`, `added.txt` and `removed.txt`. You use `added.txt` and `removed.txt` again in step 7.

To see a declaration with its doc comment at either version, run the `git -C <repository> show` line the summary prints, with the version and the file you want. The summary names the repository and the two versions the script compared. Doc comments explain defaults, filters, paging and what a removed member was for. Never filter them out.

### The wire-map script's files (entries B and C)

1. `wire-routes.txt` — each API route your code calls, and the SDK operation with that route and method. "NO operation" means the new version has no operation on that route: treat the call as removed (step 7). The file lists the operations to search.
2. `wire-records.txt` — each SDK record those operations send or return that your code reaches, member by member, with your own declaration beside it. The marks (`=`, `+`, `!`, `.`) are explained at the top of the file. A `!` line is a required member your code has no field for.
3. `wire-moved.txt` — each field name your code uses that is on none of those records: where the SDK has it now, or that no member has it any more.
4. `wire-enums.txt` — each enum those operations reach, when your code has one of its values as a string: the values your code has, and the values it does NOT have.

Then do these checks:

- **2f. Routes.** Compare the summary's route count with the calls your code makes. A route built from joined strings or constants is not found. Write each missing one in `<out>/wire-routes-in.txt` as `<METHOD> <route>` and run the same line again.
- **2g. Field names.** The script reads `[JsonProperty("...")]`, `[JsonPropertyName("...")]` and `[DataMember(Name = "...")]`. If your code builds JSON another way (anonymous objects, `JObject`, string templates), write each field name in `<out>/wire-names.txt` and run the same line again.
- **2h. `used-files.txt`.** Do 2a.
- **2i. `wire-enums.txt`.** A value your code does not have is either new, or one your code never handled. Either can come back now. For an enum your code reads, each such value is a row of the table. For a listed enum your code never reads (it shares a word such as `pending` with one your code does read), write one row: "not read by this code".

To see a declaration with its doc comment, open the file under `<out>/sdk-new`.

## 3. Write the table

Write `<out>/step1-table.md` before any edit. Its first lines are the entry (A, B or C) and each script line you ran. Add one row for:

- every SDK member your code sets or reads,
- every value your code builds itself (keys, ids, references, joined strings),
- every enum value that is new to your code: **one row per value**. A row that counts them ("16 new codes") does not count.

Entries B and C: add one row for each of these too, whether or not a script file names it. Your code did each of them by hand, and the SDK now does it or needs it set:

- credentials, and how a token is obtained and renewed;
- the base URL and its version segment, also where a URL is stored (settings, config, a database row);
- what your code reads from an error response, for each status it handles;
- retries, timeout and cancellation;
- the idempotency key of each write;
- how each list is paged;
- how the package's assemblies reach the folder your code is loaded from.

Use these columns:

```
| Member | Old: type, attributes, default | New: type, attributes, default | Longest value the code builds | What can now come back that could not before | Source: script file and line, or SDK file |
| --- | --- | --- | --- | --- | --- |
```

- Entry A: fill each row from `used-diff.txt`, `removed-used.txt`, `limits-used.txt` and `enum-values.txt`.
- Entries B and C: fill "New" from `wire-records.txt`, `wire-moved.txt` and `wire-enums.txt`, and "Old" from your own code at the place the script names. Add what the diff files say when an old SDK version was compared.
- "What can now come back" means: missing, null, an empty list, or a new enum value. Write "none" if nothing.
- "Source" names the script file and the line the row came from (`wire-enums.txt:34`), or the SDK file you opened. A row with no source is a guess.
- Every cell must be filled. A table in your head does not count.

Now change the package version (entry A), or add the package reference at `<new-tag>` (entries B and C). Change nothing else in that edit, then build.

Entries B and C: after the build, check that the SDK's assembly is in the folder your code is loaded from. A project that a host application loads as a plugin often does not copy its packages' assemblies to its output: look at `CopyLocalLockFileAssemblies` in the project file and in the sibling projects.

## 4. Load the companion skill for each kind of change

| The new version changes | Load |
| --- | --- |
| models, enums, types of fields or properties, how values are represented or accessed | `dotnet-models` |
| operations or request records | `dotnet-calling-endpoints` |
| environments, retries, timeouts or logging | `dotnet-configuration-resilience` |
| client setup | `dotnet-client-initialization` |
| credentials | `dotnet-authentication` |
| errors | `dotnet-error-handling` |
| a test you add or change | `dotnet-testing` |

Entries B and C: every kind is new to your code. Load the first six.

Where a companion skill and this skill disagree about how to get or read the SDK source, this skill wins for this task.

## 5. Rewrite each use the new version's way

- Write each use of a changed member the way its companion skill says, as in a fresh integration.
- These are defects: a string comparison on a typed member, a cast, a serializer, a `[JsonConverter]`, reflection, or any use of `src/TremvikPaymentsApi/Core/` to make the code compile.
- Change only what the new version forces.
- Keep the signature of every method, record and type in your own code that other code calls. Convert between your types and the SDK's types where you call the SDK.
- If the new SDK makes an old signature impossible, search for every caller (tests included) before you change it.

Entries B and C — say which layer you replace:

- The layer you replace is the one that talks to the API: the code that builds URLs, headers and JSON and reads status codes, or the old SDK's client and types.
- The layer you keep is what the rest of your code calls: your services and their signatures.
- For each class of your own that only carries JSON for the API (a wire model), decide: use the SDK's model in its place, or keep it because code outside the replaced layer uses it. Write the decision for each class under *Declarations or tests I removed, and why*. Keeping a copy of an SDK model only to avoid editing its callers is a decision too: report it.
- These are defects: a raw HTTP call to the API left beside the SDK, a second JSON serializer for the same API, the old SDK's package still referenced with no call left that needs it.

Behaviour you keep, and gaps you do not:

- "Keep the behaviour" means keep the results your code gives. It does not mean keep what the old code lacked.
- If the old code made one attempt per call, that is a gap, not a behaviour. Keep the SDK's default retries. To hold one write at one attempt, turn retries off on that call (`dotnet-configuration-resilience`, *Making a write safe under retries*, option 3). Do not turn retries off on the client for it: that also stops every read from being retried.
- If you remove something the SDK does by default, name what you removed and what it costs in the summary.

## 6. Check what you send and what comes back

### What you send

For each row of the table where your code builds a value:

- Compare the longest value the code can build with the new limit.
- Check that every member that became required gets a value. Entries B and C: every `+` and `!` line of `wire-records.txt` on a record you send.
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

For each entry in `removed-used.txt`, each "NO operation" in `wire-routes.txt`, each "NO member" in `wire-moved.txt`, and anything else your code uses that is gone:

1. **Purpose.** Write what your code used it for, as the result the caller relies on. Not the SDK member's name.
2. **Search.** Look for what gives that result in the new version, in this order:
   - the entry in `removed-used.txt`: the old doc comment or `[Obsolete]` message often names the replacement, and it lists members the same file adds;
   - members the new version adds to models your code still uses (`used-diff.txt`, or the `!` and `.` lines of `wire-records.txt`);
   - every operation of the controller that lost it, and of controllers that work on the same records, including new ones in `added.txt` and the ones `wire-routes.txt` lists under the route. Read their doc comments. Check `removed.txt` for what went with it.

   Keep the command you searched with.
3. **Replace.** If you find it, rewrite only the body of your method. The method, its signature, its callers and its tests stay. If several candidates fit, compare them. Prefer the one that gives the result in the same call and leaves the records in the same end state as before. A candidate that needs later calls to finish, or leaves pending what the old code completed, changes the method's behaviour. Report which you picked and why. Use a new member only to replace something removed.
4. **Nothing found.** Keep the method. Make it fail the same way your code already reports a provider failure. Report the lost behaviour and the search that found nothing. For a removed model member with no replacement, delete the code that sets it, and change a test only where it asserts that member.

These are defects:

- a method of your own that is deleted,
- a method left with an empty body,
- a method that returns success without calling the API.

The extension-data bag does not bring back a removed member.

## 8. Finish

Print every declaration and test your change removed. `<start>` is the commit you began from:

```
git diff -U0 <start> -- . | grep -vE '^(---|\+\+\+) ' | grep -E '^-.*\b(public|internal|protected)\b|^-\s*\[(Fact|Theory|Test|TestMethod|TestCase)'
```

For each line, find what replaced it. If nothing did, or the signature changed, either restore it or name the SDK change that made it impossible. Entries B and C: a declaration of the layer you replaced (step 5) needs no replacement; say which layer it was in.

If a new test assertion fails, find out why before you change the assertion.

Write the summary with these headings. Keep the headings also when other instructions limit the length of the summary: shorten what is under them. Claim a check only if you can name the command that ran it.

```
## How I compared the versions
## Changes that still compile, and what I did about each
## Values that can now come back differently (example, result before, result after)
## Replacements for removed members (what replaced it, where I found it, why I picked it)
## Declarations or tests I removed, and why
## Behaviour the new version cannot keep
```

Under *How I compared the versions*, write the entry (A, B or C), each script line you ran, and the files you read with the line counts the summary printed. If a script did not run, write the error it printed. "It could not run" with no error is not an answer.
