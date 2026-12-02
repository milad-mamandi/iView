# iView

A live interview copilot. It listens to both sides of an interview, notices when the interviewer asks something, and streams a first-person script for the candidate.

## Language

### Detection

**Interviewer turn**:
One finished stretch of the interviewer speaking, ending when the speech-to-text engine marks the end of their turn (a little later when the stretch ends mid-sentence, so a sentence cut by a pause stays one turn).
_Avoid_: utterance (that is any transcribed line, from either speaker), segment

**Detection**:
The decision about whether an **Interviewer turn** needs an **Answer**, and if so, which question and which interview mode. Every Detection has exactly one outcome: skipped, no question, **Repeat question**, answered, **Fallback answer**, or failed.
_Avoid_: gate result, classification, trigger

**Auto-answer**:
The on/off switch that lets every **Interviewer turn** go through **Detection** automatically. It is not part of Detection itself.
_Avoid_: auto-detect (as a setting name)

**Answer now**:
The candidate asking for an **Answer** to whatever was just asked, overriding a missed or skipped **Detection**. It skips the **Repeat question** check.
_Avoid_: force, manual trigger

**Repeat question**:
A detected question that is close to the question of the most recent **Answer**, which is therefore not answered again. **Recaps** and other kinds of response in between don't count as the most recent Answer.
_Avoid_: duplicate, similar-to-last

**Early answer**:
An **Answer** started while the interviewer is still asking a long question. When the **Interviewer turn** ends it stays, or is rewritten in place if the question grew (replaced only if it had no text yet).
_Avoid_: speculative answer, pre-answer

**Fallback answer**:
An **Answer** to the triggering **Interviewer turn**'s own text, given when the classifier fails but the turn plainly looks like a question (or the candidate pressed **Answer now**).

### Responses

**Answer**:
The copilot's script for one interviewer question. It is the kind of response that **Detection** produces.
_Avoid_: response, reply

**Recap**:
A summary of the conversation so far, asked for by the candidate. It is not an **Answer**.

### Sessions

**Interview session**:
One recorded interview, from Start to its end: its transcript, **Answers**, flags and trace. It ends completed, interrupted (recovered after a crash), or not at all when its start fails.
_Avoid_: recording, run

**Session override**:
A setting that applies to one **Interview session** only and is never saved, such as a mock interview turning **Auto-answer** off.

**Session context**:
What **Answers** are tailored to at a given moment of an **Interview session**: the active profile and where the candidate is right now (place, local time, weather).
_Avoid_: context (alone; too vague)
