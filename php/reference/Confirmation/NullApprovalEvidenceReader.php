<?php

declare(strict_types=1);

namespace AgenTools\Reference\Confirmation;

use AgenTools\Confirmation\ApprovalEvidence;
use AgenTools\Confirmation\ConfirmationRecord;
use AgenTools\Contracts\ApprovalEvidenceReader;

final class NullApprovalEvidenceReader implements ApprovalEvidenceReader
{
    public function read(ConfirmationRecord $record): ?ApprovalEvidence
    {
        return null;
    }
}
