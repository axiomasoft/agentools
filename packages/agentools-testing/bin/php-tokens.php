<?php
declare(strict_types=1);

// Parse without executing candidate source. Used by the architecture checker.
/** @return list<array{string,string,int}> */
function sourceTokens(string $source): array
{
    $result = [];
    foreach (token_get_all($source, TOKEN_PARSE) as $token) {
        if (is_array($token)) {
            if (in_array($token[0], [T_WHITESPACE, T_COMMENT, T_DOC_COMMENT, T_OPEN_TAG], true)) {
                continue;
            }
            $result[] = [token_name($token[0]), $token[1], $token[2]];
        } else {
            $result[] = [$token, $token, 0];
        }
    }
    return $result;
}

$input = stream_get_contents(STDIN);
if (($argv[1] ?? null) === '--batch') {
    $result = [];
    foreach (json_decode($input, true, flags: JSON_THROW_ON_ERROR) as $key => $source) {
        try {
            $result[$key] = ['tokens' => sourceTokens($source)];
        } catch (ParseError $error) {
            $result[$key] = ['error' => $error->getMessage()];
        }
    }
} else {
    $result = sourceTokens($input);
}
echo json_encode($result, JSON_THROW_ON_ERROR);
