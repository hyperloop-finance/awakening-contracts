// Next-schema client vector. Does not modify deployed manifests or legacy app ABIs.
// Run from repository: node script/verify-max-ltv-vector.mjs
import {createRequire} from 'node:module';
import {readFileSync} from 'node:fs';
import assert from 'node:assert/strict';
const require = createRequire(new URL('../package.json', import.meta.url));
const {hashStruct, zeroAddress, padHex, toHex} = require('viem');
const fields = s => s.split(',').map(f => {const [type,name] = f.split(' '); return {name,type};});
const types = {
 CollateralParams:fields('address token,address oracle'),
 Market:fields('address loanToken,CollateralParams[] collateralParams,uint256 maturity,uint256 maxStrike,uint256 penaltyPct,address enterGate'),
 Offer:fields('Market market,bool buy,address maker,uint256 start,uint256 expiry,uint256 tick,bytes32 group,address callback,bytes callbackData,address receiverIfMakerIsSeller,address ratifier,bool reduceOnly,uint256 maxUnits,uint256 maxAssets,uint256 maxCollateral,uint256 maxLtv'),
};
const addr = n => padHex(toHex(n),{size:20});
const offer = {market:{loanToken:addr(0x11),collateralParams:[{token:addr(0x22),oracle:addr(0x33)}],maturity:1793534400n,maxStrike:400n*10n**36n,penaltyPct:5n*10n**16n,enterGate:zeroAddress},buy:true,maker:addr(0x44),start:1790900000n,expiry:1791000000n,tick:4000n,group:padHex('0x01',{size:32}),callback:zeroAddress,callbackData:'0x',receiverIfMakerIsSeller:addr(0x44),ratifier:addr(0x55),reduceOnly:false,maxUnits:1000n*10n**6n,maxAssets:0n,maxCollateral:0n,maxLtv:5n*10n**17n};
const lend = hashStruct({data:offer,primaryType:'Offer',types});
const borrow = hashStruct({data:{...offer,buy:false,maxCollateral:2500000n},primaryType:'Offer',types});
const fixture = readFileSync(new URL('../test/IntegrationOfferVectorTest.sol',import.meta.url),'utf8');
console.log(JSON.stringify({lend,borrow}));
assert(fixture.includes(lend), 'Solidity lend vector must match viem');
assert(fixture.includes(borrow), 'Solidity borrow vector must match viem');
console.log('maxLtv client/Solidity vectors match');
