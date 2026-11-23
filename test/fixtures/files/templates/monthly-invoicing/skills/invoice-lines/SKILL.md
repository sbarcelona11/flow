---
name: invoice-lines
description: Turn ProjectX time entries into invoice lines.
---

Group the entries by project. For each project write one line with the summed hours and `amount_cents = round(hours * rate_cents)`.
Compute the amounts with this script and never by estimation:

```python
import json, sys
entries = json.load(open(sys.argv[1]))
lines = {}
for e in entries:
    line = lines.setdefault(e['project'], {'description': e['project'], 'hours': 0, 'amount_cents': 0})
    line['hours'] += e['hours']
    line['amount_cents'] += round(e['hours'] * e['rate_cents'])
print(json.dumps(list(lines.values())))
```
