;; title: invoice-verification-contract
;; version: 1.0.0
;; summary: Smart contract to record and verify vendor invoices immutably
;; description: This contract manages invoice submission, verification, approval workflow,
;;              and provides immutable record-keeping for all invoice transactions.

;; constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u300))
(define-constant ERR_INVOICE_NOT_FOUND (err u301))
(define-constant ERR_INVALID_STATUS (err u302))
(define-constant ERR_INVALID_AMOUNT (err u303))
(define-constant ERR_ALREADY_APPROVED (err u304))
(define-constant ERR_ALREADY_REJECTED (err u305))
(define-constant ERR_DESCRIPTION_REQUIRED (err u306))
(define-constant ERR_VENDOR_REQUIRED (err u307))
(define-constant ERR_CANNOT_MODIFY (err u308))

;; Invoice status constants
(define-constant STATUS_PENDING u1)
(define-constant STATUS_UNDER_REVIEW u2)
(define-constant STATUS_APPROVED u3)
(define-constant STATUS_REJECTED u4)
(define-constant STATUS_DISPUTED u5)
(define-constant STATUS_PAID u6)

;; data vars
(define-data-var invoice-counter uint u0)
(define-data-var total-invoice-value uint u0)
(define-data-var approved-invoice-count uint u0)

;; data maps
(define-map invoices
  uint
  {
    vendor: principal,
    payer: principal,
    amount: uint,
    description: (string-ascii 500),
    purchase-order-id: (optional (string-ascii 100)),
    status: uint,
    submitted-at: uint,
    reviewed-at: (optional uint),
    approved-at: (optional uint),
    rejection-reason: (optional (string-ascii 300)),
    payment-due-date: uint
  }
)

(define-map invoice-line-items
  { invoice-id: uint, item-id: uint }
  {
    description: (string-ascii 200),
    quantity: uint,
    unit-price: uint,
    total: uint
  }
)

(define-map invoice-line-item-counters uint uint)

(define-map invoice-attachments
  { invoice-id: uint, attachment-id: uint }
  {
    document-type: (string-ascii 50),
    reference: (string-ascii 200),
    uploaded-by: principal,
    uploaded-at: uint
  }
)

(define-map invoice-attachment-counters uint uint)

(define-map authorized-approvers principal bool)

(define-map vendor-invoice-counts principal uint)

;; Authorization helper functions
(define-private (is-contract-owner)
  (is-eq tx-sender CONTRACT_OWNER)
)

(define-private (is-authorized-approver)
  (default-to false (map-get? authorized-approvers tx-sender))
)

(define-private (can-approve-invoice)
  (or (is-contract-owner) (is-authorized-approver))
)

(define-private (is-invoice-vendor (invoice-id uint))
  (match (map-get? invoices invoice-id)
    invoice (is-eq tx-sender (get vendor invoice))
    false
  )
)

;; Validation helper functions
(define-private (is-valid-status (status uint))
  (and (>= status STATUS_PENDING) (<= status STATUS_PAID))
)

(define-private (is-modifiable-status (status uint))
  (or (is-eq status STATUS_PENDING) (is-eq status STATUS_UNDER_REVIEW))
)

;; public functions

;; Submit a new invoice
(define-public (submit-invoice
  (vendor principal)
  (payer principal)
  (amount uint)
  (description (string-ascii 500))
  (purchase-order-id (optional (string-ascii 100)))
  (payment-due-date uint)
)
  (let
    (
      (invoice-id (+ (var-get invoice-counter) u1))
      (current-time stacks-block-height)
      (vendor-count (default-to u0 (map-get? vendor-invoice-counts vendor)))
    )
    (asserts! (> amount u0) ERR_INVALID_AMOUNT)
    (asserts! (> (len description) u0) ERR_DESCRIPTION_REQUIRED)

    (map-set invoices invoice-id
      {
        vendor: vendor,
        payer: payer,
        amount: amount,
        description: description,
        purchase-order-id: purchase-order-id,
        status: STATUS_PENDING,
        submitted-at: current-time,
        reviewed-at: none,
        approved-at: none,
        rejection-reason: none,
        payment-due-date: payment-due-date
      }
    )

    (map-set invoice-line-item-counters invoice-id u0)
    (map-set invoice-attachment-counters invoice-id u0)
    (map-set vendor-invoice-counts vendor (+ vendor-count u1))
    (var-set invoice-counter invoice-id)
    (var-set total-invoice-value (+ (var-get total-invoice-value) amount))
    (ok invoice-id)
  )
)

;; Add line item to invoice
(define-public (add-line-item
  (invoice-id uint)
  (description (string-ascii 200))
  (quantity uint)
  (unit-price uint)
)
  (let
    (
      (invoice (unwrap! (map-get? invoices invoice-id) ERR_INVOICE_NOT_FOUND))
      (item-counter (default-to u0 (map-get? invoice-line-item-counters invoice-id)))
      (item-id (+ item-counter u1))
      (total (* quantity unit-price))
    )
    (asserts! (is-modifiable-status (get status invoice)) ERR_CANNOT_MODIFY)
    (asserts! (> quantity u0) ERR_INVALID_AMOUNT)
    (asserts! (> unit-price u0) ERR_INVALID_AMOUNT)

    (map-set invoice-line-items
      { invoice-id: invoice-id, item-id: item-id }
      {
        description: description,
        quantity: quantity,
        unit-price: unit-price,
        total: total
      }
    )

    (map-set invoice-line-item-counters invoice-id item-id)
    (ok item-id)
  )
)

;; Add attachment to invoice
(define-public (add-attachment
  (invoice-id uint)
  (document-type (string-ascii 50))
  (reference (string-ascii 200))
)
  (let
    (
      (invoice (unwrap! (map-get? invoices invoice-id) ERR_INVOICE_NOT_FOUND))
      (attachment-counter (default-to u0 (map-get? invoice-attachment-counters invoice-id)))
      (attachment-id (+ attachment-counter u1))
      (current-time stacks-block-height)
    )
    (map-set invoice-attachments
      { invoice-id: invoice-id, attachment-id: attachment-id }
      {
        document-type: document-type,
        reference: reference,
        uploaded-by: tx-sender,
        uploaded-at: current-time
      }
    )

    (map-set invoice-attachment-counters invoice-id attachment-id)
    (ok attachment-id)
  )
)

;; Update invoice status to under review
(define-public (mark-under-review (invoice-id uint))
  (let
    (
      (invoice (unwrap! (map-get? invoices invoice-id) ERR_INVOICE_NOT_FOUND))
      (current-time stacks-block-height)
    )
    (asserts! (can-approve-invoice) ERR_UNAUTHORIZED)
    (asserts! (is-eq (get status invoice) STATUS_PENDING) ERR_INVALID_STATUS)

    (map-set invoices invoice-id
      (merge invoice {
        status: STATUS_UNDER_REVIEW,
        reviewed-at: (some current-time)
      })
    )
    (ok true)
  )
)

;; Approve an invoice
(define-public (approve-invoice (invoice-id uint))
  (let
    (
      (invoice (unwrap! (map-get? invoices invoice-id) ERR_INVOICE_NOT_FOUND))
      (current-time stacks-block-height)
    )
    (asserts! (can-approve-invoice) ERR_UNAUTHORIZED)
    (asserts! (not (is-eq (get status invoice) STATUS_APPROVED)) ERR_ALREADY_APPROVED)
    (asserts! (not (is-eq (get status invoice) STATUS_REJECTED)) ERR_ALREADY_REJECTED)

    (map-set invoices invoice-id
      (merge invoice {
        status: STATUS_APPROVED,
        approved-at: (some current-time)
      })
    )

    (var-set approved-invoice-count (+ (var-get approved-invoice-count) u1))
    (ok true)
  )
)

;; Reject an invoice
(define-public (reject-invoice (invoice-id uint) (reason (string-ascii 300)))
  (let
    (
      (invoice (unwrap! (map-get? invoices invoice-id) ERR_INVOICE_NOT_FOUND))
    )
    (asserts! (can-approve-invoice) ERR_UNAUTHORIZED)
    (asserts! (not (is-eq (get status invoice) STATUS_APPROVED)) ERR_ALREADY_APPROVED)
    (asserts! (not (is-eq (get status invoice) STATUS_REJECTED)) ERR_ALREADY_REJECTED)

    (map-set invoices invoice-id
      (merge invoice {
        status: STATUS_REJECTED,
        rejection-reason: (some reason)
      })
    )
    (ok true)
  )
)

;; Dispute an invoice
(define-public (dispute-invoice (invoice-id uint))
  (let
    (
      (invoice (unwrap! (map-get? invoices invoice-id) ERR_INVOICE_NOT_FOUND))
    )
    (asserts! (or (can-approve-invoice) (is-invoice-vendor invoice-id)) ERR_UNAUTHORIZED)

    (map-set invoices invoice-id
      (merge invoice { status: STATUS_DISPUTED })
    )
    (ok true)
  )
)

;; Mark invoice as paid
(define-public (mark-as-paid (invoice-id uint))
  (let
    (
      (invoice (unwrap! (map-get? invoices invoice-id) ERR_INVOICE_NOT_FOUND))
    )
    (asserts! (can-approve-invoice) ERR_UNAUTHORIZED)
    (asserts! (is-eq (get status invoice) STATUS_APPROVED) ERR_INVALID_STATUS)

    (map-set invoices invoice-id
      (merge invoice { status: STATUS_PAID })
    )
    (ok true)
  )
)

;; Add an approver
(define-public (add-approver (approver principal))
  (begin
    (asserts! (is-contract-owner) ERR_UNAUTHORIZED)
    (ok (map-set authorized-approvers approver true))
  )
)

;; Remove an approver
(define-public (remove-approver (approver principal))
  (begin
    (asserts! (is-contract-owner) ERR_UNAUTHORIZED)
    (ok (map-delete authorized-approvers approver))
  )
)

;; read only functions

;; Get invoice details
(define-read-only (get-invoice (invoice-id uint))
  (map-get? invoices invoice-id)
)

;; Get line item
(define-read-only (get-line-item (invoice-id uint) (item-id uint))
  (map-get? invoice-line-items { invoice-id: invoice-id, item-id: item-id })
)

;; Get attachment
(define-read-only (get-attachment (invoice-id uint) (attachment-id uint))
  (map-get? invoice-attachments { invoice-id: invoice-id, attachment-id: attachment-id })
)

;; Get total invoice count
(define-read-only (get-invoice-count)
  (ok (var-get invoice-counter))
)

;; Get total invoice value
(define-read-only (get-total-invoice-value)
  (ok (var-get total-invoice-value))
)

;; Get approved invoice count
(define-read-only (get-approved-count)
  (ok (var-get approved-invoice-count))
)

;; Get vendor invoice count
(define-read-only (get-vendor-invoice-count (vendor principal))
  (ok (default-to u0 (map-get? vendor-invoice-counts vendor)))
)

;; Check if approver is authorized
(define-read-only (is-approver-authorized (approver principal))
  (default-to false (map-get? authorized-approvers approver))
)

;; Get line item count for invoice
(define-read-only (get-line-item-count (invoice-id uint))
  (ok (default-to u0 (map-get? invoice-line-item-counters invoice-id)))
)

;; Get attachment count for invoice
(define-read-only (get-attachment-count (invoice-id uint))
  (ok (default-to u0 (map-get? invoice-attachment-counters invoice-id)))
)

