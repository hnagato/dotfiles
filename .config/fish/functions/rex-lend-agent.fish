function rex-lend-agent --description "1Password の SSH agent を Rex のリモートセッションへ転送する"
    argparse h/help 's/session=' -- $argv; or return 2

    if set -q _flag_help
        echo "usage: rex-lend-agent [HOST] [-s|--session SESSION]"
        echo "  HOST と SESSION は候補が 1 つだけなら省略できる (SESSION は label か session_id)"
        return 0
    end

    set -l agent_sock "$HOME/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock"

    set -l host $argv[1]
    if test -z "$host"
        set -l hosts (rex hosts list --json | jq -r '.hosts[].host.label')
        if test (count $hosts) -ne 1
            printf '%s\n' $hosts >&2
            echo "HOST を指定してください" >&2
            return 2
        end
        set host $hosts[1]
    end

    set -l session $_flag_session
    set -l label $session
    if test -z "$session"
        set -l sessions (rex -S $host session ls --json | jq -r '.sessions[] | "\(.label)  \(.session_id)"')
        if test (count $sessions) -ne 1
            printf '%s\n' $sessions >&2
            echo "-s でセッションを指定してください" >&2
            return 2
        end
        set label (string split -m1 '  ' -- $sessions[1])[1]
        set session (string split -m1 '  ' -- $sessions[1])[2]
    end

    echo "1Password の SSH agent を $host のセッション $label に転送中 (Ctrl-C で停止)"
    rex -S $host forward ssh-agent --agent $agent_sock -s $session
end
