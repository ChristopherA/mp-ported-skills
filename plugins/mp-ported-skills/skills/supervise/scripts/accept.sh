#!/bin/sh
# accept.sh -- sourced by step.sh and resuming's state.sh: which next: step
# /supervise takes (#115), and which by-hand step state.sh offers a reorder
# past (#207). One copy of the patterns, so state.sh's supervise: offer and
# step.sh cannot disagree on them.

# A ticket's id in a next: line is `#N` on GitHub and `<feature-slug>#<NN>`
# on Local Markdown (#235): id_re matches either, as a sed BRE group, and
# the functions print it as ticket.sh takes it, `N` or `<feature-slug>#<NN>`.
accept_id_re='\([A-Za-z0-9][A-Za-z0-9._-]*\)\{0,1\}#[0-9][0-9]*'

# accept_step <line>: the ticket's id when state.sh's next: line (without
# `next: `) is /implement of a ready-for-agent ticket with nothing else in
# flight, or nothing. Case 2 names the ticket first. In case 1, an in-motion
# ticket must be the only work in flight (git's items come before it), and
# the next child's parentheses name /implement only for the ready-for-agent
# label.
accept_step() {
    printf '%s\n' "$1" | sed -n \
        -e "s/^2 \/implement \($accept_id_re\) .*/\1/p" \
        -e "s/^1 work in flight: in motion $accept_id_re [^;]*; next child \($accept_id_re\) ([^,)]*, \/implement \2, .*/\2/p" |
        sed 's/^#//'
}

# hand_step <line>: the next child's id when the line is case 1 with an
# in-motion ticket the only work in flight, as accept_step reads it, and its
# next child by hand or not ready; or nothing. state.sh offers a reorder past
# such a child (#207). step.sh stops on it, so accept_step does not take it.
hand_step() {
    printf '%s\n' "$1" | sed -n \
        -e "s/^1 work in flight: in motion $accept_id_re [^;]*; next child \($accept_id_re\) ([^,)]*, by hand): .*/\2/p" \
        -e "s/^1 work in flight: in motion $accept_id_re [^;]*; next child \($accept_id_re\) (not ready): .*/\2/p" |
        sed 's/^#//'
}
