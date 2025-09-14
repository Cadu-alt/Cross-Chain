;; Cross-Chain Bridge Contract - Secure Asset Transfer Between Chains
;; Optimized for performance with enhanced security

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_OWNER_ONLY (err u1000))
(define-constant ERR_NOT_AUTHORIZED (err u1001))
(define-constant ERR_BRIDGE_NOT_FOUND (err u1002))
(define-constant ERR_INVALID_CHAIN (err u1003))
(define-constant ERR_INSUFFICIENT_FUNDS (err u1004))
(define-constant ERR_BRIDGE_PAUSED (err u1005))
(define-constant ERR_INVALID_AMOUNT (err u1008))
(define-constant ERR_VALIDATOR_NOT_FOUND (err u1009))
(define-constant ERR_INSUFFICIENT_CONFIRMATIONS (err u1010))
(define-constant ERR_ALREADY_PROCESSED (err u1011))

;; Bridge states
(define-constant BRIDGE_STATE_PENDING u1)
(define-constant BRIDGE_STATE_CONFIRMED u2)
(define-constant BRIDGE_STATE_COMPLETED u3)

;; Configuration
(define-constant REQUIRED_CONFIRMATIONS u2)
(define-constant MAX_BRIDGE_AMOUNT u1000000000)
(define-constant BRIDGE_FEE_BPS u50) ;; 0.5%

;; Data variables
(define-data-var bridge-paused bool false)
(define-data-var next-bridge-id uint u1)
(define-data-var total-volume uint u0)

;; Bridge transaction structure
(define-map bridge-transactions
  uint ;; bridge-id
  {
    sender: principal,
    recipient: (buff 64),
    dest-chain: uint,
    amount: uint,
    fee: uint,
    create-height: uint,
    state: uint,
    confirmations: uint,
    validators-confirmed: (list 10 principal)
  }
)

;; Validator registry
(define-map validators
  principal
  {
    active: bool,
    stake-amount: uint,
    bridges-validated: uint
  }
)

;; Chain configurations
(define-map chain-configs
  uint
  {
    name: (string-ascii 20),
    active: bool,
    max-amount: uint
  }
)

;; Security functions
(define-private (is-owner)
  (is-eq tx-sender CONTRACT_OWNER)
)

(define-private (is-validator (user principal))
  (match (map-get? validators user)
    validator-data (get active validator-data)
    false
  )
)

;; Validation functions
(define-private (validate-bridge-params (dest-chain uint) (amount uint) (recipient (buff 64)))
  (and
    (> amount u0)
    (<= amount MAX_BRIDGE_AMOUNT)
    (>= dest-chain u1)
    (<= dest-chain u5)
    (> (len recipient) u0)
    (match (map-get? chain-configs dest-chain)
      config (and (get active config) (<= amount (get max-amount config)))
      false
    )
  )
)

;; Calculate bridge fee
(define-private (calculate-bridge-fee (amount uint))
  (/ (* amount BRIDGE_FEE_BPS) u10000)
)

;; Initialize supported chains
(define-public (initialize-chains)
  (begin
    (asserts! (is-owner) ERR_OWNER_ONLY)
    
    (map-set chain-configs u1 {name: "Ethereum", active: true, max-amount: u500000000})
    (map-set chain-configs u2 {name: "Bitcoin", active: true, max-amount: u100000000})
    (map-set chain-configs u3 {name: "Polygon", active: true, max-amount: u1000000000})
    
    (ok true)
  )
)

;; Register validator
(define-public (register-validator (stake-amount uint))
  (begin
    (asserts! (not (var-get bridge-paused)) ERR_BRIDGE_PAUSED)
    (asserts! (> stake-amount u10000000) ERR_INSUFFICIENT_FUNDS)
    
    (try! (stx-transfer? stake-amount tx-sender (as-contract tx-sender)))
    
    (map-set validators tx-sender {
      active: true,
      stake-amount: stake-amount,
      bridges-validated: u0
    })
    
    (ok true)
  )
)

;; Initiate bridge transaction
(define-public (initiate-bridge (dest-chain uint) (recipient (buff 64)) (amount uint))
  (let (
    (bridge-id (var-get next-bridge-id))
    (bridge-fee (calculate-bridge-fee amount))
    (total-amount (+ amount bridge-fee))
  )
    (begin
      (asserts! (not (var-get bridge-paused)) ERR_BRIDGE_PAUSED)
      (asserts! (validate-bridge-params dest-chain amount recipient) ERR_INVALID_AMOUNT)
      
      (try! (stx-transfer? total-amount tx-sender (as-contract tx-sender)))
      
      (map-set bridge-transactions bridge-id {
        sender: tx-sender,
        recipient: recipient,
        dest-chain: dest-chain,
        amount: amount,
        fee: bridge-fee,
        create-height: stacks-block-height,
        state: BRIDGE_STATE_PENDING,
        confirmations: u0,
        validators-confirmed: (list)
      })
      
      (var-set next-bridge-id (+ bridge-id u1))
      (var-set total-volume (+ (var-get total-volume) amount))
      
      (ok bridge-id)
    )
  )
)

;; Validator confirms bridge transaction
(define-public (confirm-bridge (bridge-id uint) (tx-hash (buff 32)))
  (let (
    (bridge-tx (unwrap! (map-get? bridge-transactions bridge-id) ERR_BRIDGE_NOT_FOUND))
    (current-validators (get validators-confirmed bridge-tx))
  )
    (begin
      (asserts! (not (var-get bridge-paused)) ERR_BRIDGE_PAUSED)
      (asserts! (is-validator tx-sender) ERR_VALIDATOR_NOT_FOUND)
      (asserts! (is-eq (get state bridge-tx) BRIDGE_STATE_PENDING) ERR_ALREADY_PROCESSED)
      (asserts! (is-none (index-of current-validators tx-sender)) ERR_ALREADY_PROCESSED)
      
      ;; Fixed validator list update with proper error handling
      (let (
        (new-confirmations (+ (get confirmations bridge-tx) u1))
        (updated-validators (if (< (len current-validators) u10)
                             (unwrap-panic (as-max-len? (append current-validators tx-sender) u10))
                             current-validators))
      )
        (map-set bridge-transactions bridge-id 
          (merge bridge-tx {
            confirmations: new-confirmations,
            validators-confirmed: updated-validators,
            state: (if (>= new-confirmations REQUIRED_CONFIRMATIONS) 
                     BRIDGE_STATE_CONFIRMED 
                     BRIDGE_STATE_PENDING)
          }))
      )
      
      ;; Update validator stats
      (match (map-get? validators tx-sender)
        validator-data
        (map-set validators tx-sender 
          (merge validator-data {bridges-validated: (+ (get bridges-validated validator-data) u1)}))
        false
      )
      
      (ok true)
    )
  )
)

;; Complete bridge transaction
(define-public (complete-bridge (bridge-id uint))
  (let (
    (bridge-tx (unwrap! (map-get? bridge-transactions bridge-id) ERR_BRIDGE_NOT_FOUND))
  )
    (begin
      (asserts! (not (var-get bridge-paused)) ERR_BRIDGE_PAUSED)
      (asserts! (is-eq (get state bridge-tx) BRIDGE_STATE_CONFIRMED) ERR_INSUFFICIENT_CONFIRMATIONS)
      (asserts! (>= (get confirmations bridge-tx) REQUIRED_CONFIRMATIONS) ERR_INSUFFICIENT_CONFIRMATIONS)
      
      (map-set bridge-transactions bridge-id 
        (merge bridge-tx {state: BRIDGE_STATE_COMPLETED}))
      
      (ok true)
    )
  )
)

;; Emergency functions
(define-public (pause-bridge)
  (begin
    (asserts! (is-owner) ERR_OWNER_ONLY)
    (var-set bridge-paused true)
    (ok true)
  )
)

(define-public (unpause-bridge)
  (begin
    (asserts! (is-owner) ERR_OWNER_ONLY)
    (var-set bridge-paused false)
    (ok true)
  )
)

(define-public (emergency-withdraw (amount uint))
  (begin
    (asserts! (is-owner) ERR_OWNER_ONLY)
    (asserts! (> amount u0) ERR_INVALID_AMOUNT)
    (try! (as-contract (stx-transfer? amount tx-sender CONTRACT_OWNER)))
    (ok true)
  )
)

;; Read-only functions
(define-read-only (get-bridge-transaction (bridge-id uint))
  (map-get? bridge-transactions bridge-id)
)

(define-read-only (get-validator (validator principal))
  (map-get? validators validator)
)

(define-read-only (get-chain-config (chain-config-id uint))
  (map-get? chain-configs chain-config-id)
)

(define-read-only (get-platform-stats)
  {
    total-volume: (var-get total-volume),
    bridge-fee: BRIDGE_FEE_BPS,
    is-paused: (var-get bridge-paused)
  }
)

(define-read-only (estimate-bridge-fee (amount uint))
  (calculate-bridge-fee amount)
)

(define-read-only (get-bridge-status (bridge-id uint))
  (match (map-get? bridge-transactions bridge-id)
    bridge-tx
    {
      state: (get state bridge-tx),
      confirmations: (get confirmations bridge-tx),
      required-confirmations: REQUIRED_CONFIRMATIONS,
      progress: (/ (* (get confirmations bridge-tx) u100) REQUIRED_CONFIRMATIONS)
    }
    {state: u0, confirmations: u0, required-confirmations: u0, progress: u0}
  )
)
