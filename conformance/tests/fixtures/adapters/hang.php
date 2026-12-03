#!/usr/bin/env php
<?php

declare(strict_types=1);

// Answers the handshake, then never replies to a run request. Records its pid so
// the test can prove the runner terminated it.
$pidFile = getenv('HANG_PID_FILE');
if (is_string($pidFile) && $pidFile !== '') {
    file_put_contents($pidFile, (string) getmypid());
}

while (($line = fgets(STDIN)) !== false) {
    $message = json_decode($line, true, 512, JSON_THROW_ON_ERROR);
    if (($message['type'] ?? '') === 'start') {
        echo json_encode(['type' => 'ready', 'sdk' => 'fixture/hang', 'spec_rev' => $message['spec_rev'], 'declared_level' => 'L1']) . "\n";
    }
    if (($message['type'] ?? '') === 'run') {
        sleep(60);
    }
}
