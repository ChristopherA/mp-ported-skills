# commit-messages.awk -- the messages the `git commit` commands of a
# session's Bash calls give, for arrivals.sh (#336).
#
# Reads one Bash call a line, in the order they started:
#   <start epoch> TAB <result epoch, or nothing> TAB <command, \037 for each newline>
# and prints, for each `git commit` in a call with a result whose message it
# can read:
#   <start epoch> TAB <result epoch> TAB <subject>
# From `-F <file>` the subject is the first line of the latest heredoc that wrote
# the file, in this call or an earlier one, the two paths compared as
# written with quotes left out; a variable in that line stays as written.
# From `-m <text>` it is the first text's first paragraph, with \001 for each
# variable or substitution, which may stand for any text; a text of nothing
# but those is not printed.
#
# It reads the command as the shell does, so a `git commit` in a quoted
# string, a comment or a heredoc's body is not one the call ran. It does not
# follow which commands run: one in a branch not taken, or in a function not
# called, is printed too, and its time must still fit. It is not
# command_segments (shared-action-classify.sh), which leaves out heredoc
# bodies, redirections and which words were expanded, all needed here. What
# it cannot read (an eval, a script's text) it prints nothing for, and
# arrivals.sh then lists the commit.
#
# Run it with LC_ALL=C: it reads the command a byte at a time.

BEGIN { FS = "\t"; ANY = "\001" }
{
    from = $1; to = $2
    text = substr($0, length($1) + length($2) + 3)
    gsub(/\037/, "\n", text)
    N = split(text, C, ""); P = 1
    events = heredocs = waiting = unrun = 0
    while (P <= N) list("")
    settle()
}

# list: the commands from P to the closer that ends them (")" or a
# backtick; "" for the whole text). Each one goes to command() as its n
# words, W with ANY for each expansion and R as written; hd, the heredoc on
# its stdin; and out, the file its stdout goes to, added to when app is set.
# A heredoc's body starts at the next newline, which can come after the
# closer, as in `(cat >f <<E) && x`, so pend is shared by every list.
function list(closer,    c, n, W, R, fd, hd, out, app, piped, i, dash) {
    n = hd = app = 0; fd = out = ""
    while (P <= N) {
        c = C[P]
        if (c == " " || c == "\t") { P++; fd = ""; continue }
        if (c == "\\" && C[P + 1] == "\n") { P += 2; continue }
        if (c == "#") { while (P <= N && C[P] != "\n") P++; continue }
        if (c == "(" && n && C[P - 1] == "=") {
            # An array's words, which run nothing.
            P++; unrun++; list(")"); unrun--; continue
        }
        if (c == "(" && !n && C[P + 1] == "(") { balance("(", ")"); continue }
        if (c == "&" && C[P + 1] == ">") { P++; fd = ""; c = ">" }
        if (c == closer || index("\n;|&()", c)) {
            piped = command(W, R, n, hd, out, app)
            n = hd = app = 0; fd = out = ""
            P++
            if (c == "|" && C[P] == "|") P++
            else if (c == "|") {
                hd = piped
                if (C[P] == "&") P++
            }
            if (c == closer) return
            if (c == "(") list(")")
            if (c == "\n") { for (i = 1; i <= waiting; i++) body(pend[i]); waiting = 0 }
            continue
        }
        if ((c == "<" || c == ">") && C[P + 1] == "(") {
            P += 2; list(")"); n++; W[n] = R[n] = ANY; continue
        }
        if (c == "<") {
            P++
            if (C[P] == "<" && C[P + 1] != "<") {
                P++; dash = (C[P] == "-"); if (dash) P++
                target(closer)
                heredocs++; delim[heredocs] = WR; quoted[heredocs] = WQ; tabs[heredocs] = dash
                pend[++waiting] = heredocs
                if (fd == "" || fd == "0") hd = heredocs
            } else {
                while (index("<&>", C[P]) && P <= N) P++
                target(closer)
            }
            fd = ""; continue
        }
        if (c == ">") {
            P++; dash = 0
            if (C[P] == ">") { dash = 1; P++ }
            if (C[P] == "|" || C[P] == "!") P++
            if (C[P] == "&") P++
            target(closer)
            if ((fd == "" || fd == "1") && WR !~ /^[0-9-]*$/) { out = WR; app = dash }
            fd = ""; continue
        }
        word(closer)
        if (WR ~ /^[0-9]+$/ && !WQ && (C[P] == "<" || C[P] == ">")) { fd = WR; continue }
        if (n && !WQ && (WR == "}" || WR == "]]")) {
            # zsh needs no separator after either (#341): what follows is a
            # command of its own, with the } or ]] as its first word.
            command(W, R, n, hd, out, app); n = hd = app = 0; out = ""
        }
        n++; W[n] = WT; R[n] = WR
    }
    command(W, R, n, hd, out, app)
}

# target: the word a redirection names.
function target(closer) {
    while (C[P] == " " || C[P] == "\t") P++
    word(closer)
}

# word: the word at P. Sets WT to its text with ANY for each expansion, WR
# to its text with each expansion as written, and WQ when any was quoted.
function word(closer,    c, t, r, q) {
    t = r = ""; q = 0
    while (P <= N) {
        c = C[P]
        if (c == closer || index(" \t\n;&|()<>", c)) break
        if (c == "\\") {
            q = 1
            if (C[P + 1] != "\n") { t = t C[P + 1]; r = r C[P + 1] }
            P += 2
        } else if (c == "'") {
            q = 1
            for (P++; P <= N && C[P] != "'"; P++) { t = t C[P]; r = r C[P] }
            P++
        } else if (c == "$" && C[P + 1] == "'") {
            q = 1
            for (P += 2; P <= N && C[P] != "'"; P++) {
                c = C[P]
                if (c == "\\") { c = C[++P]; if (c == "n") c = "\n"; else if (c == "t") c = "\t" }
                t = t c; r = r c
            }
            P++
        } else if (c == "\"") {
            q = 1
            for (P++; P <= N && C[P] != "\""; ) {
                c = C[P]
                if (c == "\\" && index("$`\"\\\n", C[P + 1])) {
                    if (C[P + 1] != "\n") { t = t C[P + 1]; r = r C[P + 1] }
                    P += 2
                } else if (c == "$" || c == "`") {
                    t = t expansion(); r = r XR
                } else { t = t c; r = r c; P++ }
            }
            P++
        } else if (c == "$" || c == "`") {
            t = t expansion(); r = r XR
        } else { t = t c; r = r c; P++ }
    }
    WT = t; WR = r; WQ = q
}

# expansion: passes the expansion at P, reading the commands of a
# substitution, and returns ANY, or a $ that starts none. XR is its text.
function expansion(    s, d, r) {
    s = P; d = C[P + 1]
    if (C[P] == "`") { P++; list("`") }
    else if (d == "(" && C[P + 2] == "(") { P++; balance("(", ")") }
    else if (d == "(") { P += 2; list(")") }
    else if (d == "{") { P++; balance("{", "}") }
    else if (d ~ /^[A-Za-z_]$/) {
        for (P++; C[P] ~ /^[A-Za-z0-9_]$/; ) P++
        # zsh, which runs the calls, reads $v[1] as one expansion.
        if (C[P] == "[") balance("[", "]")
    }
    else if (d ~ /^[0-9@*#?$!-]$/) P += 2
    else { P++; XR = "$"; return "$" }
    r = ""
    for (; s < P && s <= N; s++) r = r C[s]
    XR = r
    return ANY
}

# balance: passes the text from the open bracket at P to the one closing it.
function balance(open, close_,    depth) {
    depth = 0
    for (; P <= N; P++) {
        if (C[P] == "\\") P++
        else if (C[P] == open) depth++
        else if (C[P] == close_ && --depth == 0) { P++; return }
    }
}

# body: passes heredoc h's body, whose first line starts at P, and keeps
# that first line as first[h].
function body(h,    line, seen) {
    seen = 0; first[h] = ""
    while (P <= N) {
        line = ""
        for (; P <= N && C[P] != "\n"; P++) line = line C[P]
        P++
        if (tabs[h]) sub(/^\t+/, "", line)
        if (line == delim[h]) return
        if (!seen++) {
            if (!quoted[h]) line = unescape(line)
            sub(/[ \t\r]+$/, "", line)
            first[h] = line
        }
    }
}

# unescape: a line of an unquoted heredoc, its escaping backslashes removed.
function unescape(s,    i, r, c) {
    r = ""
    for (i = 1; i <= length(s); i++) {
        c = substr(s, i, 1)
        if (c == "\\" && index("$`\\", substr(s, i + 1, 1)) && i < length(s)) c = substr(s, ++i, 1)
        r = r c
    }
    return r
}

# command: records what one simple command does here: a file its heredoc hd
# writes, or a commit. The records wait for settle(), since a heredoc's body
# comes after the rest of its line, as in `cat >f <<E && git commit -F f`.
# Returns the heredoc a `cat` hands on to its stdout, for the next command of
# a pipeline, as in `cat <<E | tee f`, or 0.
function command(W, R, n, hd, out, app,    i, j, name) {
    if (unrun) return 0
    for (i = 1; i <= n; i++) {
        if (i == 1 && n > 1 && (R[1] == "}" || R[1] == "]]")) continue
        if (W[i] ~ /^[A-Za-z_][A-Za-z0-9_]*[+]?=/) continue
        if (W[i] ~ /^(if|then|elif|else|while|until|do|!|[{]|time|always|command|exec|nohup|noglob)$/) continue
        if (W[i] != "env") break
        while (W[i + 1] ~ /^-/ && i < n) i += (W[i + 1] == "-u") ? 2 : 1
    }
    name = (i <= n) ? W[i] : ""
    sub(/^.*\//, "", name)
    if (hd && (name == "cat" || name == "")) {
        for (j = i + 1; j <= n && W[j] == "-"; ) j++
        if (j > n && out == "") return hd
        if (j > n) wrote(out, hd, app)
    } else if (hd && name == "tee") {
        for (j = i + 1; j <= n && W[j] ~ /^-/; j++) if (W[j] ~ /^(-[a-z]*a|--append)/) app = 1
        for (; j <= n; j++) wrote(R[j], hd, app)
    } else if (name == "git") {
        for (i++; i <= n && W[i] ~ /^-/; i++)
            if (W[i] ~ /^(-C|-c|--git-dir|--work-tree|--namespace)$/) i++
        if (i <= n && W[i] == "commit") commit(W, R, n, i + 1)
    }
    return 0
}

function wrote(file, hd, app) {
    kind[++events] = "wrote"; what[events] = file; from_hd[events] = hd; appended[events] = app
}

# commit: records the message source of a `git commit` whose arguments start
# at word i: its first -m or its -F, alone, joined or in a cluster.
function commit(W, R, n, i,    j, o) {
    for (; i <= n && W[i] != "--"; i++) {
        if (W[i] ~ /^--message=/) { said(substr(W[i], 11)); return }
        if (W[i] ~ /^--file=/) { named(substr(R[i], 8)); return }
        if (W[i] == "--message") { if (i < n) said(W[i + 1]); return }
        if (W[i] == "--file") { if (i < n) named(R[i + 1]); return }
        if (W[i] ~ /^--(author|date|template|reuse-message|reedit-message|fixup|squash|trailer|cleanup|pathspec-from-file)$/) { i++; continue }
        if (W[i] !~ /^-[A-Za-z]/) continue
        for (j = 2; j <= length(W[i]); j++) {
            o = substr(W[i], j, 1)
            if (o == "S" || o == "u") break
            if (!index("mFCct", o)) continue
            # The value is the rest of this word, or the next one.
            if (j < length(W[i])) {
                if (o == "m") { said(substr(W[i], j + 1)); return }
                if (o == "F") { named(substr(R[i], j + 1)); return }
            } else {
                i++
                if (i <= n && o == "m") { said(W[i]); return }
                if (i <= n && o == "F") { named(R[i]); return }
            }
            break
        }
    }
}

function said(message) {
    sub(/^[ \t\n]+/, "", message)
    if (match(message, /\n[ \t]*\n/)) message = substr(message, 1, RSTART - 1)
    sub(/[ \t\n]+$/, "", message)
    gsub(/\n/, " ", message)
    kind[++events] = "said"; what[events] = message
}

function named(file) { kind[++events] = "named"; what[events] = file }

# settle: takes the call's records in order, once every body is read.
function settle(    e, f) {
    for (e = 1; e <= events; e++) {
        f = what[e]
        if (kind[e] == "wrote") {
            if (!appended[e] || !(f in file)) file[f] = first[from_hd[e]]
        } else {
            if (kind[e] == "named") f = (f in file) ? file[f] : ""
            if (to != "" && f ~ /[^\001 \t]/) print from "\t" to "\t" f
        }
    }
}
