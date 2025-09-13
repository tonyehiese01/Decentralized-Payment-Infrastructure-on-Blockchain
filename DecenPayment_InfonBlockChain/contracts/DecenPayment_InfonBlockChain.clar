;; Decentralized Payment Infrastructure (DPI) Smart Contract
;; A comprehensive payment system with escrow, recurring payments, and multi-signature support

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u100))
(define-constant ERR_INSUFFICIENT_BALANCE (err u101))
(define-constant ERR_PAYMENT_NOT_FOUND (err u102))
(define-constant ERR_PAYMENT_ALREADY_COMPLETED (err u103))
(define-constant ERR_PAYMENT_EXPIRED (err u104))
(define-constant ERR_INVALID_AMOUNT (err u105))
(define-constant ERR_INVALID_RECIPIENT (err u106))
(define-constant ERR_ESCROW_NOT_FOUND (err u107))
(define-constant ERR_ESCROW_ALREADY_RELEASED (err u108))
(define-constant ERR_NOT_PARTICIPANT (err u109))
(define-constant ERR_SIGNATURE_REQUIRED (err u110))
(define-constant ERR_ALREADY_SIGNED (err u111))

;; Data Variables
(define-data-var payment-id-nonce uint u0)
(define-data-var escrow-id-nonce uint u0)
(define-data-var contract-fee uint u100) ;; 1% fee (100 basis points)
(define-data-var fee-collector principal CONTRACT_OWNER)

;; Data Maps
(define-map payments
  uint
  {
    sender: principal,
    recipient: principal,
    amount: uint,
    description: (string-utf8 256),
    status: (string-ascii 20),
    created-at: uint,
    completed-at: (optional uint),
    payment-type: (string-ascii 20)
  }
)

(define-map escrows
  uint
  {
    buyer: principal,
    seller: principal,
    arbitrator: (optional principal),
    amount: uint,
    description: (string-utf8 256),
    status: (string-ascii 20),
    created-at: uint,
    released-at: (optional uint),
    buyer-approved: bool,
    seller-approved: bool,
    arbitrator-decision: (optional bool)
  }
)

(define-map recurring-payments
  uint
  {
    sender: principal,
    recipient: principal,
    amount: uint,
    interval: uint,
    description: (string-utf8 256),
    last-payment: uint,
    next-payment: uint,
    active: bool,
    payments-made: uint
  }
)

(define-map user-balances
  principal
  uint
)

(define-map multi-sig-wallets
  uint
  {
    owners: (list 5 principal),
    required-signatures: uint,
    balance: uint
  }
)

(define-map multi-sig-transactions
  uint
  {
    wallet-id: uint,
    recipient: principal,
    amount: uint,
    description: (string-utf8 256),
    signatures: (list 5 principal),
    executed: bool,
    created-by: principal
  }
)

(define-data-var multi-sig-wallet-nonce uint u0)
(define-data-var multi-sig-tx-nonce uint u0)

;; Private Functions
(define-private (get-next-payment-id)
  (let ((current-id (var-get payment-id-nonce)))
    (var-set payment-id-nonce (+ current-id u1))
    current-id
  )
)

(define-private (get-next-escrow-id)
  (let ((current-id (var-get escrow-id-nonce)))
    (var-set escrow-id-nonce (+ current-id u1))
    current-id
  )
)

(define-private (calculate-fee (amount uint))
  (/ (* amount (var-get contract-fee)) u10000)
)

(define-private (get-user-balance (user principal))
  (default-to u0 (map-get? user-balances user))
)

(define-private (set-user-balance (user principal) (balance uint))
  (map-set user-balances user balance)
)

(define-private (simulate-current-time)
  ;; Since block-height is not available, we use a simple counter-based approach
  ;; Combined with payment nonce for uniqueness
  (+ (var-get payment-id-nonce) (var-get escrow-id-nonce) u1000)
)

;; Public Functions

;; Deposit funds to user balance
(define-public (deposit (amount uint))
  (let ((sender tx-sender)
        (current-balance (get-user-balance sender)))
    (asserts! (> amount u0) ERR_INVALID_AMOUNT)
    (try! (stx-transfer? amount sender (as-contract tx-sender)))
    (set-user-balance sender (+ current-balance amount))
    (ok amount)
  )
)

;; Withdraw funds from user balance
(define-public (withdraw (amount uint))
  (let ((sender tx-sender)
        (current-balance (get-user-balance sender)))
    (asserts! (>= current-balance amount) ERR_INSUFFICIENT_BALANCE)
    (try! (as-contract (stx-transfer? amount tx-sender sender)))
    (set-user-balance sender (- current-balance amount))
    (ok amount)
  )
)

;; Create instant payment
(define-public (create-payment (recipient principal) (amount uint) (description (string-utf8 256)))
  (let ((payment-id (get-next-payment-id))
        (sender tx-sender)
        (sender-balance (get-user-balance sender))
        (fee (calculate-fee amount))
        (total-amount (+ amount fee)))
    (asserts! (> amount u0) ERR_INVALID_AMOUNT)
    (asserts! (not (is-eq sender recipient)) ERR_INVALID_RECIPIENT)
    (asserts! (>= sender-balance total-amount) ERR_INSUFFICIENT_BALANCE)
    
    ;; Transfer funds
    (set-user-balance sender (- sender-balance total-amount))
    (set-user-balance recipient (+ (get-user-balance recipient) amount))
    (set-user-balance (var-get fee-collector) (+ (get-user-balance (var-get fee-collector)) fee))
    
    ;; Record payment
    (map-set payments payment-id {
      sender: sender,
      recipient: recipient,
      amount: amount,
      description: description,
      status: "completed",
      created-at: (simulate-current-time),
      completed-at: (some (simulate-current-time)),
      payment-type: "instant"
    })
    
    (ok payment-id)
  )
)

;; Create escrow payment
(define-public (create-escrow (seller principal) (amount uint) (description (string-utf8 256)) (arbitrator (optional principal)))
  (let ((escrow-id (get-next-escrow-id))
        (buyer tx-sender)
        (buyer-balance (get-user-balance buyer)))
    (asserts! (> amount u0) ERR_INVALID_AMOUNT)
    (asserts! (not (is-eq buyer seller)) ERR_INVALID_RECIPIENT)
    (asserts! (>= buyer-balance amount) ERR_INSUFFICIENT_BALANCE)
    
    ;; Lock funds in escrow
    (set-user-balance buyer (- buyer-balance amount))
    
    ;; Create escrow record
    (map-set escrows escrow-id {
      buyer: buyer,
      seller: seller,
      arbitrator: arbitrator,
      amount: amount,
      description: description,
      status: "active",
      created-at: (simulate-current-time),
      released-at: none,
      buyer-approved: false,
      seller-approved: false,
      arbitrator-decision: none
    })
    
    (ok escrow-id)
  )
)

;; Approve escrow release (buyer or seller)
(define-public (approve-escrow (escrow-id uint))
  (let ((escrow-data (unwrap! (map-get? escrows escrow-id) ERR_ESCROW_NOT_FOUND))
        (sender tx-sender))
    (asserts! (is-eq (get status escrow-data) "active") ERR_ESCROW_ALREADY_RELEASED)
    
    (if (is-eq sender (get buyer escrow-data))
      ;; Buyer approval
      (let ((updated-escrow (merge escrow-data { buyer-approved: true })))
        (map-set escrows escrow-id updated-escrow)
        (if (get seller-approved updated-escrow)
          (release-escrow-funds escrow-id)
          (ok true)
        )
      )
      ;; Seller approval
      (if (is-eq sender (get seller escrow-data))
        (let ((updated-escrow (merge escrow-data { seller-approved: true })))
          (map-set escrows escrow-id updated-escrow)
          (if (get buyer-approved updated-escrow)
            (release-escrow-funds escrow-id)
            (ok true)
          )
        )
        ERR_NOT_PARTICIPANT
      )
    )
  )
)

;; Private function to release escrow funds
(define-private (release-escrow-funds (escrow-id uint))
  (let ((escrow-data (unwrap! (map-get? escrows escrow-id) ERR_ESCROW_NOT_FOUND))
        (fee (calculate-fee (get amount escrow-data)))
        (seller-amount (- (get amount escrow-data) fee)))
    
    ;; Transfer funds to seller and fee to collector
    (set-user-balance (get seller escrow-data) 
      (+ (get-user-balance (get seller escrow-data)) seller-amount))
    (set-user-balance (var-get fee-collector) 
      (+ (get-user-balance (var-get fee-collector)) fee))
    
    ;; Update escrow status
    (map-set escrows escrow-id 
      (merge escrow-data { 
        status: "completed", 
        released-at: (some (simulate-current-time)) 
      }))
    
    (ok true)
  )
)

;; Create recurring payment
(define-public (create-recurring-payment (recipient principal) (amount uint) (interval uint) (description (string-utf8 256)))
  (let ((payment-id (get-next-payment-id))
        (sender tx-sender)
        (current-time (simulate-current-time)))
    (asserts! (> amount u0) ERR_INVALID_AMOUNT)
    (asserts! (> interval u0) ERR_INVALID_AMOUNT)
    (asserts! (not (is-eq sender recipient)) ERR_INVALID_RECIPIENT)
    
    (map-set recurring-payments payment-id {
      sender: sender,
      recipient: recipient,
      amount: amount,
      interval: interval,
      description: description,
      last-payment: current-time,
      next-payment: (+ current-time interval),
      active: true,
      payments-made: u0
    })
    
    (ok payment-id)
  )
)

;; Execute recurring payment
(define-public (execute-recurring-payment (payment-id uint))
  (let ((payment-data (unwrap! (map-get? recurring-payments payment-id) ERR_PAYMENT_NOT_FOUND))
        (sender-balance (get-user-balance (get sender payment-data)))
        (current-time (simulate-current-time))
        (fee (calculate-fee (get amount payment-data)))
        (total-amount (+ (get amount payment-data) fee)))
    
    (asserts! (get active payment-data) ERR_PAYMENT_ALREADY_COMPLETED)
    (asserts! (>= current-time (get next-payment payment-data)) ERR_PAYMENT_EXPIRED)
    (asserts! (>= sender-balance total-amount) ERR_INSUFFICIENT_BALANCE)
    
    ;; Execute payment
    (set-user-balance (get sender payment-data) (- sender-balance total-amount))
    (set-user-balance (get recipient payment-data) 
      (+ (get-user-balance (get recipient payment-data)) (get amount payment-data)))
    (set-user-balance (var-get fee-collector) 
      (+ (get-user-balance (var-get fee-collector)) fee))
    
    ;; Update recurring payment
    (map-set recurring-payments payment-id
      (merge payment-data {
        last-payment: current-time,
        next-payment: (+ current-time (get interval payment-data)),
        payments-made: (+ (get payments-made payment-data) u1)
      }))
    
    (ok true)
  )
)

;; Cancel recurring payment
(define-public (cancel-recurring-payment (payment-id uint))
  (let ((payment-data (unwrap! (map-get? recurring-payments payment-id) ERR_PAYMENT_NOT_FOUND)))
    (asserts! (is-eq tx-sender (get sender payment-data)) ERR_UNAUTHORIZED)
    (asserts! (get active payment-data) ERR_PAYMENT_ALREADY_COMPLETED)
    
    (map-set recurring-payments payment-id
      (merge payment-data { active: false }))
    
    (ok true)
  )
)

;; Multi-signature wallet functions
(define-public (create-multi-sig-wallet (owners (list 5 principal)) (required-signatures uint))
  (let ((wallet-id (var-get multi-sig-wallet-nonce)))
    (asserts! (> required-signatures u0) ERR_INVALID_AMOUNT)
    (asserts! (<= required-signatures (len owners)) ERR_INVALID_AMOUNT)
    
    (map-set multi-sig-wallets wallet-id {
      owners: owners,
      required-signatures: required-signatures,
      balance: u0
    })
    
    (var-set multi-sig-wallet-nonce (+ wallet-id u1))
    (ok wallet-id)
  )
)

;; Deposit to multi-sig wallet
(define-public (deposit-to-multi-sig (wallet-id uint) (amount uint))
  (let ((wallet-data (unwrap! (map-get? multi-sig-wallets wallet-id) ERR_PAYMENT_NOT_FOUND))
        (sender-balance (get-user-balance tx-sender)))
    (asserts! (>= sender-balance amount) ERR_INSUFFICIENT_BALANCE)
    
    (set-user-balance tx-sender (- sender-balance amount))
    (map-set multi-sig-wallets wallet-id
      (merge wallet-data { balance: (+ (get balance wallet-data) amount) }))
    
    (ok true)
  )
)

;; Read-only functions
(define-read-only (get-payment (payment-id uint))
  (map-get? payments payment-id)
)

(define-read-only (get-escrow (escrow-id uint))
  (map-get? escrows escrow-id)
)

(define-read-only (get-balance (user principal))
  (get-user-balance user)
)

(define-read-only (get-recurring-payment (payment-id uint))
  (map-get? recurring-payments payment-id)
)

(define-read-only (get-contract-fee)
  (var-get contract-fee)
)

;; Admin functions
(define-public (set-contract-fee (new-fee uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (var-set contract-fee new-fee)
    (ok true)
  )
)

(define-public (set-fee-collector (new-collector principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (var-set fee-collector new-collector)
    (ok true)
  )
)