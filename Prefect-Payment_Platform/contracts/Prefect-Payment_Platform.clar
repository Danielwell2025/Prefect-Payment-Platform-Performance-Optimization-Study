;; Prefect Payment Platform Performance Optimization Contract
;; Optimized for high-throughput payment processing without block height dependency

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u100))
(define-constant ERR_INSUFFICIENT_FUNDS (err u101))
(define-constant ERR_PAYMENT_NOT_FOUND (err u102))
(define-constant ERR_PAYMENT_ALREADY_PROCESSED (err u103))
(define-constant ERR_INVALID_AMOUNT (err u104))
(define-constant ERR_ESCROW_LOCKED (err u105))
(define-constant ERR_BATCH_LIMIT_EXCEEDED (err u106))

;; Data Variables
(define-data-var payment-sequence uint u0)
(define-data-var total-volume uint u0)
(define-data-var platform-fee-rate uint u250) ;; 2.5% in basis points
(define-data-var max-batch-size uint u50)
(define-data-var emergency-pause bool false)

;; Data Maps
(define-map payments
  { payment-id: uint }
  {
    payer: principal,
    recipient: principal,
    amount: uint,
    fee: uint,
    status: (string-ascii 20),
    created-at: uint,
    processed-at: uint,
    metadata: (string-utf8 256)
  }
)

(define-map user-balances
  { user: principal }
  { balance: uint, escrowed: uint }
)

(define-map payment-batches
  { batch-id: uint }
  {
    creator: principal,
    payment-count: uint,
    total-amount: uint,
    status: (string-ascii 20),
    created-at: uint
  }
)

(define-map escrow-locks
  { lock-id: uint }
  {
    user: principal,
    amount: uint,
    unlock-sequence: uint,
    created-at: uint
  }
)

;; Performance optimization: User activity tracking
(define-map user-stats
  { user: principal }
  {
    total-sent: uint,
    total-received: uint,
    payment-count: uint,
    last-activity: uint
  }
)

;; Read-only functions

(define-read-only (get-payment (payment-id uint))
  (map-get? payments { payment-id: payment-id })
)

(define-read-only (get-user-balance (user principal))
  (default-to { balance: u0, escrowed: u0 }
    (map-get? user-balances { user: user }))
)

(define-read-only (get-platform-stats)
  {
    total-payments: (var-get payment-sequence),
    total-volume: (var-get total-volume),
    fee-rate: (var-get platform-fee-rate),
    is-paused: (var-get emergency-pause)
  }
)

(define-read-only (get-user-stats (user principal))
  (default-to 
    { total-sent: u0, total-received: u0, payment-count: u0, last-activity: u0 }
    (map-get? user-stats { user: user }))
)

(define-read-only (calculate-fee (amount uint))
  (/ (* amount (var-get platform-fee-rate)) u10000)
)

;; Private functions

(define-private (update-user-balance (user principal) (amount int) (escrow-amount int))
  (let
    (
      (current-balance (get-user-balance user))
      (new-balance (+ (get balance current-balance) (if (> amount 0) (to-uint amount) u0)))
      (new-escrow (+ (get escrowed current-balance) (if (> escrow-amount 0) (to-uint escrow-amount) u0)))
    )
    (map-set user-balances
      { user: user }
      { balance: (if (< amount 0) (- (get balance current-balance) (to-uint (- 0 amount))) new-balance),
        escrowed: (if (< escrow-amount 0) (- (get escrowed current-balance) (to-uint (- 0 escrow-amount))) new-escrow) }
    )
  )
)

(define-private (update-user-stats (user principal) (sent-amount uint) (received-amount uint))
  (let
    (
      (current-stats (get-user-stats user))
      (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    )
    (map-set user-stats
      { user: user }
      {
        total-sent: (+ (get total-sent current-stats) sent-amount),
        total-received: (+ (get total-received current-stats) received-amount),
        payment-count: (+ (get payment-count current-stats) u1),
        last-activity: current-time
      }
    )
  )
)

;; Public functions

(define-public (deposit (amount uint))
  (begin
    (asserts! (not (var-get emergency-pause)) ERR_UNAUTHORIZED)
    (asserts! (> amount u0) ERR_INVALID_AMOUNT)
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    (update-user-balance tx-sender (to-int amount) 0)
    (ok true)
  )
)

(define-public (withdraw (amount uint))
  (let
    (
      (user-balance (get-user-balance tx-sender))
      (available-balance (- (get balance user-balance) (get escrowed user-balance)))
    )
    (asserts! (not (var-get emergency-pause)) ERR_UNAUTHORIZED)
    (asserts! (>= available-balance amount) ERR_INSUFFICIENT_FUNDS)
    (try! (as-contract (stx-transfer? amount tx-sender tx-sender)))
    (update-user-balance tx-sender (- 0 (to-int amount)) 0)
    (ok true)
  )
)

(define-public (create-payment (recipient principal) (amount uint) (metadata (string-utf8 256)))
  (let
    (
      (payment-id (+ (var-get payment-sequence) u1))
      (fee (calculate-fee amount))
      (total-cost (+ amount fee))
      (payer-balance (get-user-balance tx-sender))
      (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    )
    (asserts! (not (var-get emergency-pause)) ERR_UNAUTHORIZED)
    (asserts! (> amount u0) ERR_INVALID_AMOUNT)
    (asserts! (>= (get balance payer-balance) total-cost) ERR_INSUFFICIENT_FUNDS)
    
    ;; Create payment record
    (map-set payments
      { payment-id: payment-id }
      {
        payer: tx-sender,
        recipient: recipient,
        amount: amount,
        fee: fee,
        status: "pending",
        created-at: current-time,
        processed-at: u0,
        metadata: metadata
      }
    )
    
    ;; Update balances
    (update-user-balance tx-sender (- 0 (to-int total-cost)) 0)
    (update-user-balance recipient (to-int amount) 0)
    
    ;; Update stats
    (update-user-stats tx-sender amount u0)
    (update-user-stats recipient u0 amount)
    
    ;; Update global counters
    (var-set payment-sequence payment-id)
    (var-set total-volume (+ (var-get total-volume) amount))
    
    (ok payment-id)
  )
)

(define-public (process-payment (payment-id uint))
  (let
    (
      (payment (unwrap! (get-payment payment-id) ERR_PAYMENT_NOT_FOUND))
      (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    )
    (asserts! (is-eq (get status payment) "pending") ERR_PAYMENT_ALREADY_PROCESSED)
    (asserts! (or (is-eq tx-sender (get payer payment)) 
                  (is-eq tx-sender (get recipient payment))
                  (is-eq tx-sender CONTRACT_OWNER)) ERR_UNAUTHORIZED)
    
    ;; Update payment status
    (map-set payments
      { payment-id: payment-id }
      (merge payment { status: "completed", processed-at: current-time })
    )
    
    (ok true)
  )
)

;; Batch processing for performance optimization
(define-public (create-payment-batch (payments-data (list 50 { recipient: principal, amount: uint })))
  (let
    (
      (batch-id (+ (var-get payment-sequence) u1))
      (batch-count (len payments-data))
      (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    )
    (asserts! (not (var-get emergency-pause)) ERR_UNAUTHORIZED)
    (asserts! (<= batch-count (var-get max-batch-size)) ERR_BATCH_LIMIT_EXCEEDED)
    
    ;; Process batch
    (let
      (
        (total-batch-amount (fold calculate-batch-total payments-data u0))
        (total-fees (calculate-fee total-batch-amount))
        (total-cost (+ total-batch-amount total-fees))
        (payer-balance (get-user-balance tx-sender))
      )
      (asserts! (>= (get balance payer-balance) total-cost) ERR_INSUFFICIENT_FUNDS)
      
      ;; Create batch record
      (map-set payment-batches
        { batch-id: batch-id }
        {
          creator: tx-sender,
          payment-count: batch-count,
          total-amount: total-batch-amount,
          status: "processing",
          created-at: current-time
        }
      )
      
      ;; Update payer balance
      (update-user-balance tx-sender (- 0 (to-int total-cost)) 0)
      
      ;; Update global stats
      (var-set total-volume (+ (var-get total-volume) total-batch-amount))
      
      (ok batch-id)
    )
  )
)

(define-private (calculate-batch-total (payment { recipient: principal, amount: uint }) (accumulator uint))
  (+ accumulator (get amount payment))
)

;; Escrow functionality for performance optimization
(define-public (create-escrow (amount uint) (unlock-delay uint))
  (let
    (
      (lock-id (+ (var-get payment-sequence) u1))
      (user-balance (get-user-balance tx-sender))
      (unlock-sequence (+ (var-get payment-sequence) unlock-delay))
      (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    )
    (asserts! (not (var-get emergency-pause)) ERR_UNAUTHORIZED)
    (asserts! (>= (get balance user-balance) amount) ERR_INSUFFICIENT_FUNDS)
    
    ;; Create escrow lock
    (map-set escrow-locks
      { lock-id: lock-id }
      {
        user: tx-sender,
        amount: amount,
        unlock-sequence: unlock-sequence,
        created-at: current-time
      }
    )
    
    ;; Move funds to escrow
    (update-user-balance tx-sender (- 0 (to-int amount)) (to-int amount))
    
    (ok lock-id)
  )
)

(define-public (release-escrow (lock-id uint))
  (let
    (
      (escrow (unwrap! (map-get? escrow-locks { lock-id: lock-id }) ERR_PAYMENT_NOT_FOUND))
      (current-sequence (var-get payment-sequence))
    )
    (asserts! (is-eq tx-sender (get user escrow)) ERR_UNAUTHORIZED)
    (asserts! (>= current-sequence (get unlock-sequence escrow)) ERR_ESCROW_LOCKED)
    
    ;; Release escrowed funds
    (update-user-balance tx-sender (to-int (get amount escrow)) (- 0 (to-int (get amount escrow))))
    
    ;; Remove escrow lock
    (map-delete escrow-locks { lock-id: lock-id })
    
    (ok true)
  )
)

;; Admin functions
(define-public (set-platform-fee-rate (new-rate uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (asserts! (<= new-rate u1000) ERR_INVALID_AMOUNT) ;; Max 10%
    (var-set platform-fee-rate new-rate)
    (ok true)
  )
)

(define-public (toggle-emergency-pause)
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (var-set emergency-pause (not (var-get emergency-pause)))
    (ok (var-get emergency-pause))
  )
)

(define-public (set-max-batch-size (new-size uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (asserts! (and (> new-size u0) (<= new-size u100)) ERR_INVALID_AMOUNT)
    (var-set max-batch-size new-size)
    (ok true)
  )
)

;; Withdraw platform fees (admin only)
(define-public (withdraw-fees (amount uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (try! (as-contract (stx-transfer? amount tx-sender CONTRACT_OWNER)))
    (ok true)
  )
)