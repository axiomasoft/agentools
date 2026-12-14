<?php

declare(strict_types=1);

namespace AgenTools\Schema;

enum CanonProfile: string
{
    case Rfc8785V1 = 'rfc8785-v1';
    case Legacy202609Escaped = 'legacy-2026-09-escaped';
    case Legacy202609Untagged = 'legacy-2026-09-untagged';
}
