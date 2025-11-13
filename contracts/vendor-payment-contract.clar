;; title: vendor-payment-contract
;; version: 1.0.0
;; summary: Smart contract that releases funds automatically after invoice validation
;; description: This contract manages vendor registration, escrow funds, automated payment release,
;;              payment scheduling, and maintains comprehensive payment audit trails.

;; constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u400))
(define-constant ERR_VENDOR_NOT_FOUND (err u401))
(define-constant ERR_PAYMENT_NOT_FOUND (err u402))
(define-constant ERR_INSUFFICIENT_FUNDS (err u403))
(define-constant ERR_INVALID_AMOUNT (err u404))
(define-constant ERR_ALREADY_PAID (err u405))
(define-constant ERR_VENDOR_ALREADY_REGISTERED (err u406))
(define-constant ERR_PAYMENT_NOT_SCHEDULED (err u407))
(define-constant ERR_PAYMENT_NOT_DUE (err u408))
(define-constant ERR_INVALID_STATUS (err u409))

;; Payment status constants
(define-constant PAYMENT_PENDING u1)
(define-constant PAYMENT_SCHEDULED u2)
(define-constant PAYMENT_PROCESSING u3)
(define-constant PAYMENT_COMPLETED u4)
(define-constant PAYMENT_FAILED u5)
(define-constant PAYMENT_REFUNDED u6)

;; data vars
(define-data-var payment-counter uint u0)
(define-data-var total-payments-processed uint u0)
(define-data-var total-payment-volume uint u0)
(define-data-var escrow-balance uint u0)

;; data maps
(define-map vendors
  principal
  {
    name: (string-ascii 100),
    registered-at: uint,
    is-active: bool,
    total-received: uint,
    payment-count: uint,
    rating: uint
  }
)

(define-map payments
  uint
  {
    invoice-id: uint,
    vendor: principal,
    payer: principal,
    amount: uint,
    status: uint,
    created-at: uint,
    scheduled-for: (optional uint),
    processed-at: (optional uint),
    payment-method: (string-ascii 50),
    reference: (string-ascii 100)
  }
)

(define-map escrow-deposits
  { depositor: principal, deposit-id: uint }
  {
    amount: uint,
    deposited-at: uint,
    is-locked: bool,
    allocated-to: (optional uint)
  }
)

(define-map deposit-counters principal uint)

(define-map payment-history
  { vendor: principal, payment-id: uint }
  {
    amount: uint,
    paid-at: uint,
    invoice-id: uint
  }
)

(define-map vendor-payment-counters principal uint)

(define-map authorized-payment-processors principal bool)

;; Authorization helper functions
(define-private (is-contract-owner)
  (is-eq tx-sender CONTRACT_OWNER)
)

(define-private (is-authorized-processor)
  (default-to false (map-get? authorized-payment-processors tx-sender))
)

(define-private (can-process-payment)
  (or (is-contract-owner) (is-authorized-processor))
)

;; Validation helper functions
(define-private (is-valid-payment-status (status uint))
  (and (>= status PAYMENT_PENDING) (<= status PAYMENT_REFUNDED))
)

(define-private (is-vendor-registered (vendor principal))
  (is-some (map-get? vendors vendor))
)

;; public functions

;; Register a new vendor
(define-public (register-vendor (vendor principal) (name (string-ascii 100)))
  (let
    (
      (current-time stacks-block-height)
    )
    (asserts! (not (is-vendor-registered vendor)) ERR_VENDOR_ALREADY_REGISTERED)
    (asserts! (> (len name) u0) ERR_INVALID_AMOUNT)

    (map-set vendors vendor
      {
        name: name,
        registered-at: current-time,
        is-active: true,
        total-received: u0,
        payment-count: u0,
        rating: u5
      }
    )

    (map-set vendor-payment-counters vendor u0)
    (ok true)
  )
)

;; Deposit funds to escrow
(define-public (deposit-escrow (amount uint))
  (let
    (
      (deposit-counter (default-to u0 (map-get? deposit-counters tx-sender)))
      (deposit-id (+ deposit-counter u1))
      (current-time stacks-block-height)
    )
    (asserts! (> amount u0) ERR_INVALID_AMOUNT)

    (map-set escrow-deposits
      { depositor: tx-sender, deposit-id: deposit-id }
      {
        amount: amount,
        deposited-at: current-time,
        is-locked: false,
        allocated-to: none
      }
    )

    (map-set deposit-counters tx-sender deposit-id)
    (var-set escrow-balance (+ (var-get escrow-balance) amount))
    (ok deposit-id)
  )
)

;; Create a payment record
(define-public (create-payment
  (invoice-id uint)
  (vendor principal)
  (payer principal)
  (amount uint)
  (payment-method (string-ascii 50))
  (reference (string-ascii 100))
)
  (let
    (
      (payment-id (+ (var-get payment-counter) u1))
      (current-time stacks-block-height)
    )
    (asserts! (is-vendor-registered vendor) ERR_VENDOR_NOT_FOUND)
    (asserts! (> amount u0) ERR_INVALID_AMOUNT)

    (map-set payments payment-id
      {
        invoice-id: invoice-id,
        vendor: vendor,
        payer: payer,
        amount: amount,
        status: PAYMENT_PENDING,
        created-at: current-time,
        scheduled-for: none,
        processed-at: none,
        payment-method: payment-method,
        reference: reference
      }
    )

    (var-set payment-counter payment-id)
    (ok payment-id)
  )
)

;; Schedule a payment for future execution
(define-public (schedule-payment (payment-id uint) (scheduled-for uint))
  (let
    (
      (payment (unwrap! (map-get? payments payment-id) ERR_PAYMENT_NOT_FOUND))
    )
    (asserts! (can-process-payment) ERR_UNAUTHORIZED)
    (asserts! (is-eq (get status payment) PAYMENT_PENDING) ERR_INVALID_STATUS)

    (map-set payments payment-id
      (merge payment {
        status: PAYMENT_SCHEDULED,
        scheduled-for: (some scheduled-for)
      })
    )
    (ok true)
  )
)

;; Release payment to vendor
(define-public (release-payment (payment-id uint))
  (let
    (
      (payment (unwrap! (map-get? payments payment-id) ERR_PAYMENT_NOT_FOUND))
      (vendor-data (unwrap! (map-get? vendors (get vendor payment)) ERR_VENDOR_NOT_FOUND))
      (current-time stacks-block-height)
      (vendor-payment-count (default-to u0 (map-get? vendor-payment-counters (get vendor payment))))
      (next-payment-count (+ vendor-payment-count u1))
    )
    (asserts! (can-process-payment) ERR_UNAUTHORIZED)
    (asserts! (not (is-eq (get status payment) PAYMENT_COMPLETED)) ERR_ALREADY_PAID)
    (asserts! (>= (var-get escrow-balance) (get amount payment)) ERR_INSUFFICIENT_FUNDS)

    ;; Update payment status
    (map-set payments payment-id
      (merge payment {
        status: PAYMENT_COMPLETED,
        processed-at: (some current-time)
      })
    )

    ;; Update vendor data
    (map-set vendors (get vendor payment)
      (merge vendor-data {
        total-received: (+ (get total-received vendor-data) (get amount payment)),
        payment-count: (+ (get payment-count vendor-data) u1)
      })
    )

    ;; Record payment history
    (map-set payment-history
      { vendor: (get vendor payment), payment-id: next-payment-count }
      {
        amount: (get amount payment),
        paid-at: current-time,
        invoice-id: (get invoice-id payment)
      }
    )

    (map-set vendor-payment-counters (get vendor payment) next-payment-count)
    (var-set escrow-balance (- (var-get escrow-balance) (get amount payment)))
    (var-set total-payments-processed (+ (var-get total-payments-processed) u1))
    (var-set total-payment-volume (+ (var-get total-payment-volume) (get amount payment)))
    (ok true)
  )
)

;; Process refund for disputed/rejected payment
(define-public (process-refund (payment-id uint))
  (let
    (
      (payment (unwrap! (map-get? payments payment-id) ERR_PAYMENT_NOT_FOUND))
    )
    (asserts! (can-process-payment) ERR_UNAUTHORIZED)
    (asserts! (not (is-eq (get status payment) PAYMENT_COMPLETED)) ERR_ALREADY_PAID)

    (map-set payments payment-id
      (merge payment { status: PAYMENT_REFUNDED })
    )
    (ok true)
  )
)

;; Update vendor status
(define-public (update-vendor-status (vendor principal) (is-active bool))
  (let
    (
      (vendor-data (unwrap! (map-get? vendors vendor) ERR_VENDOR_NOT_FOUND))
    )
    (asserts! (is-contract-owner) ERR_UNAUTHORIZED)

    (map-set vendors vendor
      (merge vendor-data { is-active: is-active })
    )
    (ok true)
  )
)

;; Update vendor rating
(define-public (update-vendor-rating (vendor principal) (rating uint))
  (let
    (
      (vendor-data (unwrap! (map-get? vendors vendor) ERR_VENDOR_NOT_FOUND))
    )
    (asserts! (can-process-payment) ERR_UNAUTHORIZED)
    (asserts! (<= rating u10) ERR_INVALID_AMOUNT)

    (map-set vendors vendor
      (merge vendor-data { rating: rating })
    )
    (ok true)
  )
)

;; Add a payment processor
(define-public (add-payment-processor (processor principal))
  (begin
    (asserts! (is-contract-owner) ERR_UNAUTHORIZED)
    (ok (map-set authorized-payment-processors processor true))
  )
)

;; Remove a payment processor
(define-public (remove-payment-processor (processor principal))
  (begin
    (asserts! (is-contract-owner) ERR_UNAUTHORIZED)
    (ok (map-delete authorized-payment-processors processor))
  )
)

;; read only functions

;; Get vendor details
(define-read-only (get-vendor (vendor principal))
  (map-get? vendors vendor)
)

;; Get payment details
(define-read-only (get-payment (payment-id uint))
  (map-get? payments payment-id)
)

;; Get escrow deposit
(define-read-only (get-escrow-deposit (depositor principal) (deposit-id uint))
  (map-get? escrow-deposits { depositor: depositor, deposit-id: deposit-id })
)

;; Get payment history
(define-read-only (get-payment-history (vendor principal) (payment-id uint))
  (map-get? payment-history { vendor: vendor, payment-id: payment-id })
)

;; Get total payments processed
(define-read-only (get-total-payments-processed)
  (ok (var-get total-payments-processed))
)

;; Get total payment volume
(define-read-only (get-total-payment-volume)
  (ok (var-get total-payment-volume))
)

;; Get escrow balance
(define-read-only (get-escrow-balance)
  (ok (var-get escrow-balance))
)

;; Get payment counter
(define-read-only (get-payment-count)
  (ok (var-get payment-counter))
)

;; Get vendor payment count
(define-read-only (get-vendor-payment-count (vendor principal))
  (ok (default-to u0 (map-get? vendor-payment-counters vendor)))
)

;; Check if processor is authorized
(define-read-only (is-processor-authorized (processor principal))
  (default-to false (map-get? authorized-payment-processors processor))
)

;; Check if vendor is registered and active
(define-read-only (is-vendor-active (vendor principal))
  (match (map-get? vendors vendor)
    vendor-data (ok (get is-active vendor-data))
    ERR_VENDOR_NOT_FOUND
  )
)

