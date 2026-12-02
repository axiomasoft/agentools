<?php

declare(strict_types=1);

namespace AgenTools\Error;

/** A structured tool-execution error; protocol errors deliberately use another channel. */
final readonly class ToolError
{
    /**
     * @param array<string, mixed>|\stdClass|null $context
     * @param array<string, mixed>|\stdClass|null $exampleOfValidCall
     * @param array<string, mixed> $additionalMembers
     */
    public function __construct(
        public string $code,
        public string $category,
        public bool $retryable,
        public string $title,
        public ?string $detail = null,
        public array|\stdClass|null $context = null,
        public array|\stdClass|null $exampleOfValidCall = null,
        public array $additionalMembers = [],
    ) {
        if ($title === '') {
            throw new \InvalidArgumentException('A tool error title must not be empty.');
        }

        if (preg_match('/^.+\.([a-z0-9_]+)\.([a-z][a-z0-9_]*)$/', $code, $match) !== 1 || $match[1] !== $category) {
            throw new \InvalidArgumentException('A tool error code must have the form <vendor>.<category>.<slug>.');
        }
    }

    /** @param array<string, mixed> $payload */
    public static function fromArray(array $payload): self
    {
        foreach (['code', 'category', 'title'] as $required) {
            if (!isset($payload[$required]) || !is_string($payload[$required])) {
                throw new \InvalidArgumentException(sprintf('%s must be a string.', $required));
            }
        }
        if (!isset($payload['retryable']) || !is_bool($payload['retryable'])) {
            throw new \InvalidArgumentException('retryable must be a boolean.');
        }
        $detail = null;
        if (array_key_exists('detail', $payload)) {
            if (!is_string($payload['detail'])) {
                throw new \InvalidArgumentException('detail must be a string.');
            }
            $detail = $payload['detail'];
        }
        $context = self::optionalObject($payload, 'context');
        $example = self::optionalObject($payload, 'example_of_valid_call');
        ErrorCategoryOpenEnum::parse($payload['category']);
        $known = ['code', 'category', 'retryable', 'title', 'detail', 'context', 'example_of_valid_call'];
        $additional = [];
        foreach ($payload as $member => $value) {
            $name = (string) $member;
            if (in_array($name, $known, true)) {
                continue;
            }
            $additional[$name] = $value;
        }

        return new self(
            $payload['code'],
            $payload['category'],
            $payload['retryable'],
            $payload['title'],
            $detail,
            $context,
            $example,
            $additional,
        );
    }

    /**
     * @param array<string, mixed> $payload
     * @return array<string, mixed>|\stdClass|null
     */
    private static function optionalObject(array $payload, string $key): array|\stdClass|null
    {
        if (!array_key_exists($key, $payload)) {
            return null;
        }
        if ($payload[$key] instanceof \stdClass) {
            return $payload[$key];
        }
        if (!is_array($payload[$key]) || array_is_list($payload[$key])) {
            throw new \InvalidArgumentException(sprintf('%s must be an object.', $key));
        }
        $object = [];
        foreach ($payload[$key] as $member => $value) {
            if (!is_string($member)) {
                throw new \InvalidArgumentException(sprintf('%s must be an object.', $key));
            }
            $object[$member] = $value;
        }

        return $object;
    }

    /** @return array<string, mixed> */
    public function toArray(): array
    {
        $document = array_filter([
            'code' => $this->code,
            'category' => $this->category,
            'retryable' => $this->retryable,
            'title' => $this->title,
            'detail' => $this->detail,
            'context' => $this->context,
            'example_of_valid_call' => $this->exampleOfValidCall,
        ], static fn (mixed $value): bool => $value !== null);
        foreach ($this->additionalMembers as $member => $value) {
            if (!array_key_exists($member, $document)) {
                $document[$member] = $value;
            }
        }

        return $document;
    }
}
