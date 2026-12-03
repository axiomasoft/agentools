#!/usr/bin/env php
<?php

declare(strict_types=1);

// Sends the ready reply and exits immediately, so the runner sees a closed
// process together with an unread final message.
while (($line = fgets(STDIN)) !== false) {
    $message = json_decode($line, true, 512, JSON_THROW_ON_ERROR);
    if (($message['type'] ?? '') === 'start') {
        echo json_encode(['type' => 'ready', 'sdk' => 'fixture/exit', 'spec_rev' => $message['spec_rev'], 'declared_level' => 'L1']) . "\n";
        exit(0);
    }
}
