function rex-ssh --description "Remote Login を使わずに Rex ホストへ SSH する (Rex の forward 経由)"
    argparse h/help 's/session=' -- $argv; or return 2

    if set -q _flag_help
        echo "usage: rex-ssh [HOST] [-s|--session SESSION]"
        echo "  HOST と SESSION は候補が 1 つだけなら省略できる (SESSION は label か session_id)"
        echo "  HOST 側の rex-sshd (127.0.0.1:2222) を SESSION の block で起動し、forward 越しに接続する (終了時に閉じる)"
        echo "  ペインを下に開く: rex run --split=below -- fish -c 'rex-ssh mac-mini'"
        echo "  HOST 側の agent socket のパスが固定なので、同じ HOST への rex-ssh は 1 つだけ動かせる"
        return 0
    end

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
    if test -z "$session"
        set -l sessions (rex -S $host session ls --json | jq -r '.sessions[] | "\(.label)  \(.session_id)"')
        if test (count $sessions) -ne 1
            printf '%s\n' $sessions >&2
            echo "-s でセッションを指定してください" >&2
            return 2
        end
        set session (string split -m1 '  ' -- $sessions[1])[2]
    end

    # .ssh/config と同じ: 使える agent があればそれ、なければ 1Password
    set -l agent $SSH_AUTH_SOCK
    if test -z "$agent"; or not SSH_AUTH_SOCK=$agent ssh-add -l >/dev/null 2>&1
        set agent "$HOME/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock"
    end

    set -l sock (string trim -r -c / -- $TMPDIR)"/rex-ssh-$host-$fish_pid.sock"

    rex -S $host forward new -s $session -L "$sock:localhost:2222" \
        -R '~/.local/state/rex-sshd/agent.sock:'"$agent" &
    set -l fwd (jobs -lp | tail -1)

    set -l ready 0
    for i in (seq 50)
        test -S $sock; and set ready 1; and break
        kill -0 $fwd 2>/dev/null; or break
        sleep 0.2
    end
    if test $ready -eq 0
        echo "forward を開始できませんでした" >&2
        kill -INT $fwd 2>/dev/null
        wait $fwd 2>/dev/null
        return 1
    end

    # sshd は起動時の agent socket にしか繋がらないので、rex-ssh ごとに起動し直して終了時に閉じる
    set -l old (rex -S $host block ls -s $session --json | jq -r '.blocks[] | select(.label == "rex-sshd") | .block_id')
    test -n "$old"; and rex -S $host block close -s $session $old >/dev/null

    set -l status_code 1
    set -l block (rex -S $host run -s $session --label rex-sshd --keep-open --focus=false --json -- sh -c 'exec "$HOME/.local/bin/rex-sshd"' | jq -r '.block_ids[0] // empty')
    set -l listening 0
    if test -n "$block"
        for i in (seq 50)
            rex -S $host capture -s $session -b $block | string match -rq 'Server listening'; and set listening 1; and break
            sleep 0.2
        end
    end

    if test $listening -eq 1
        ssh -o ProxyCommand="/usr/bin/nc -U $sock" -o HostKeyAlias=rex-sshd-$host \
            -o StrictHostKeyChecking=accept-new -o ControlMaster=no -o ControlPath=none rex-sshd-$host
        set status_code $status
    else
        test -n "$block"; and rex -S $host capture -s $session -b $block --trim | tail -n 10 >&2
        echo "rex-sshd を起動できませんでした" >&2
    end

    test -n "$block"; and rex -S $host block close -s $session $block >/dev/null
    # SIGINT で止めると forward の block が片付く (kill すると残る)
    kill -INT $fwd 2>/dev/null
    wait $fwd 2>/dev/null
    return $status_code
end
